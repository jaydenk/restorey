import Foundation
import Synchronization
import Testing

/// At most `limit` tests that run restic at once.
///
/// Swift Testing starts every test together, and each test that runs restic starts its own process, which spends
/// about half a second of CPU deriving the repository key (2.5 s for `init`). Unlimited, that was 118 processes at
/// once: minutes of a 3-core CI runner, during which every timing-sensitive test starved. See
/// docs/superpowers/specs/2026-12-01-restic-test-slots-design.md.
///
/// Tests take a slot with the `.runsRestic` trait, for their whole run (a test never needs two, so the limit can't
/// deadlock). Waiters are served in order; a cancelled wait takes no slot.
public final class ResticSlots: Sendable {
    /// One core is left for everything else: 2 slots on a 3-core runner. `RESTOREY_RESTIC_TEST_SLOTS` overrides it,
    /// to reproduce a smaller machine.
    public static let shared = ResticSlots(limit: defaultLimit(
        environment: ProcessInfo.processInfo.environment, cores: ProcessInfo.processInfo.activeProcessorCount))

    static func defaultLimit(environment: [String: String], cores: Int) -> Int {
        if let value = environment["RESTOREY_RESTIC_TEST_SLOTS"], let limit = Int(value), limit > 0 { return limit }
        return max(1, cores - 1)
    }

    /// Set for the run of a test covered by `.runsRestic`.
    @TaskLocal public static var isHeld = false

    public struct NotHeld: Error, CustomStringConvertible {
        public var description: String {
            "this test runs restic outside .runsRestic: add the trait to the test or its suite (ResticSlots.swift)"
        }
    }

    /// Throws unless the current test holds a slot. The helpers that hand out the vendored restic call it, so a
    /// test without the trait fails on its first run instead of quietly bringing the burst back.
    public static func requireHeld() throws {
        guard isHeld else { throw NotHeld() }
    }

    private struct State {
        var free: Int
        var nextID = 0
        var waiters: [(id: Int, continuation: CheckedContinuation<Void, any Error>)] = []
    }

    private let state: Mutex<State>

    public init(limit: Int) {
        precondition(limit > 0)
        state = Mutex(State(free: limit))
    }

    public var freeCount: Int { state.withLock { $0.free } }
    public var waiterCount: Int { state.withLock { $0.waiters.count } }

    public func acquire() async throws {
        let id = state.withLock { state in
            state.nextID += 1
            return state.nextID
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let outcome: Result<Void, any Error>? = state.withLock { state in
                    if Task.isCancelled { return .failure(CancellationError()) }
                    if state.free > 0 {
                        state.free -= 1
                        return .success(())
                    }
                    state.waiters.append((id, continuation))
                    return nil
                }
                if let outcome { continuation.resume(with: outcome) }
            }
        } onCancel: {
            let waiter = state.withLock { state -> CheckedContinuation<Void, any Error>? in
                guard let index = state.waiters.firstIndex(where: { $0.id == id }) else { return nil }
                return state.waiters.remove(at: index).continuation
            }
            waiter?.resume(throwing: CancellationError())
        }
    }

    /// Hands the slot to the longest waiter, or frees it.
    public func release() {
        let next = state.withLock { state -> CheckedContinuation<Void, any Error>? in
            if state.waiters.isEmpty {
                state.free += 1
                return nil
            }
            return state.waiters.removeFirst().continuation
        }
        next?.resume()
    }
}

/// Holds a `ResticSlots.shared` slot for each test case it covers, and that test case's time limit. On a suite it
/// applies to every test in it.
///
/// The time limit is the trait's, not `.timeLimit`'s: Swift Testing counts time spent in a scope against
/// `.timeLimit`, so a test queued for a slot would run out its limit before starting (86 did with 2 slots). Here the
/// limit runs from when the test gets its slot. A `.timeLimit` on the test or a suite above it is refused.
public struct RunsResticTrait: TestTrait, SuiteTrait, TestScoping {
    public let timeLimit: Duration
    let slots: ResticSlots

    init(timeLimit: Duration, slots: ResticSlots = .shared) {
        self.timeLimit = timeLimit
        self.slots = slots
    }

    public var isRecursive: Bool { true }

    static func conflictingTimeLimit(in traits: [any Trait]) -> Bool {
        traits.contains { $0 is TimeLimitTrait }
    }

    public func provideScope(
        for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void
    ) async throws {
        if Self.conflictingTimeLimit(in: test.traits) {
            Issue.record("\(test.name) has .timeLimit with .runsRestic, which would count the wait for a slot: give the limit to .runsRestic(timeLimit:)")
        }
        try await slots.acquire()
        defer { slots.release() }
        try await ResticSlots.$isHeld.withValue(true) {
            try await withoutActuallyEscaping(function) { body in
                try await withThrowingTaskGroup(of: Bool.self) { group in
                    group.addTask { try await body(); return true }
                    group.addTask { try await Task.sleep(for: timeLimit); return false }
                    let finished = try await group.next() ?? true
                    group.cancelAll()
                    if finished { return }
                    Issue.record("Time limit was exceeded: \(timeLimit) after the test got its restic slot")
                    // Wait for the cancelled test to wind down; what it throws now is the cancellation.
                    while (try? await group.next()) != nil {}
                }
            }
        }
    }
}

extension Trait where Self == RunsResticTrait {
    /// The test runs the vendored restic: it waits for one of `ResticSlots.shared`'s slots, holds it throughout, and
    /// has 3 minutes from getting it.
    public static var runsRestic: Self { RunsResticTrait(timeLimit: .seconds(180)) }

    /// As `runsRestic`, with `timeLimit` from getting the slot.
    public static func runsRestic(timeLimit: Duration) -> Self { RunsResticTrait(timeLimit: timeLimit) }
}
