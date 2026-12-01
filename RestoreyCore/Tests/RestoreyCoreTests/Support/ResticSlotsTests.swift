import Synchronization
import Testing
@testable import TestSupport

/// The limit on tests that run restic at once (docs/superpowers/specs/2026-12-01-restic-test-slots-design.md).
struct ResticSlotsTests {
    /// Polls until `condition` holds; the slots' own state changes synchronously, so a few yields suffice.
    private func settle(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<1000 {
            if condition() { return true }
            await Task.yield()
        }
        return condition()
    }

    @Test func theNextAcquireWaitsUntilARelease() async throws {
        let slots = ResticSlots(limit: 2)
        try await slots.acquire()
        try await slots.acquire()
        let third = Mutex(false)
        let waiter = Task {
            try await slots.acquire()
            third.withLock { $0 = true }
        }
        #expect(await settle { slots.waiterCount == 1 })
        #expect(!third.withLock { $0 })

        slots.release()
        try await waiter.value
        #expect(third.withLock { $0 })
        #expect(slots.freeCount == 0)
    }

    @Test func waitersAreServedInOrder() async throws {
        let slots = ResticSlots(limit: 1)
        try await slots.acquire()
        let order = Mutex<[Int]>([])
        var waiters: [Task<Void, any Error>] = []
        for i in 0..<3 {
            waiters.append(Task {
                try await slots.acquire()
                order.withLock { $0.append(i) }
                slots.release()
            })
            #expect(await settle { slots.waiterCount == i + 1 })
        }
        slots.release()
        for waiter in waiters { try await waiter.value }
        #expect(order.withLock { $0 } == [0, 1, 2])
        #expect(slots.freeCount == 1)
    }

    @Test func aCancelledWaiterTakesNoSlot() async throws {
        let slots = ResticSlots(limit: 1)
        try await slots.acquire()
        let waiter = Task { try await slots.acquire() }
        #expect(await settle { slots.waiterCount == 1 })
        waiter.cancel()
        await #expect(throws: CancellationError.self) { try await waiter.value }
        #expect(slots.waiterCount == 0)

        slots.release()
        #expect(slots.freeCount == 1)
    }

    @Test func theLimitLeavesOneCoreUnlessOverridden() {
        #expect(ResticSlots.defaultLimit(environment: [:], cores: 3) == 2)
        #expect(ResticSlots.defaultLimit(environment: [:], cores: 1) == 1)
        #expect(ResticSlots.defaultLimit(environment: ["RESTOREY_RESTIC_TEST_SLOTS": "4"], cores: 10) == 4)
        #expect(ResticSlots.defaultLimit(environment: ["RESTOREY_RESTIC_TEST_SLOTS": "0"], cores: 10) == 9)
        #expect(ResticSlots.defaultLimit(environment: ["RESTOREY_RESTIC_TEST_SLOTS": "x"], cores: 10) == 9)
    }

    @Test func requireRefusesOutsideTheTrait() {
        #expect(throws: ResticSlots.NotHeld.self) { try ResticSlots.requireHeld() }
    }

    @Test(.runsRestic) func requireAcceptsInsideTheTrait() throws {
        try ResticSlots.requireHeld()
    }

    /// The time limit runs from when the test gets its slot: a long wait for one is not counted.
    @Test func waitingForASlotIsNotCountedAgainstTheTimeLimit() async throws {
        let slots = ResticSlots(limit: 1)
        try await slots.acquire()
        let trait = RunsResticTrait(timeLimit: .milliseconds(300), slots: slots)
        let test = try #require(Test.current)
        let ran = Mutex(false)
        let scoped = Task {
            try await trait.provideScope(for: test, testCase: nil) { ran.withLock { $0 = true } }
        }
        #expect(await settle { slots.waiterCount == 1 })
        try await Task.sleep(for: .milliseconds(600))
        slots.release()
        try await scoped.value
        #expect(ran.withLock { $0 })
        #expect(slots.freeCount == 1)
    }

    @Test func aTestPastItsLimitIsAnIssueAndIsCancelled() async throws {
        let slots = ResticSlots(limit: 1)
        let trait = RunsResticTrait(timeLimit: .milliseconds(100), slots: slots)
        let test = try #require(Test.current)
        let cancelled = Mutex(false)
        try await withKnownIssue {
            try await trait.provideScope(for: test, testCase: nil) {
                do { try await Task.sleep(for: .seconds(60)) } catch { cancelled.withLock { $0 = true } }
            }
        } matching: { issue in
            issue.comments.contains { $0.rawValue.contains("Time limit was exceeded") }
        }
        #expect(cancelled.withLock { $0 })
        #expect(slots.freeCount == 1)
    }

    @Test func aThrowingTestReleasesItsSlot() async throws {
        struct Boom: Error {}
        let slots = ResticSlots(limit: 1)
        let trait = RunsResticTrait(timeLimit: .seconds(60), slots: slots)
        let test = try #require(Test.current)
        await #expect(throws: Boom.self) {
            try await trait.provideScope(for: test, testCase: nil) { throw Boom() }
        }
        #expect(slots.freeCount == 1)
    }

    /// `.timeLimit` would count the wait for a slot, so it doesn't go with `.runsRestic`.
    @Test func aTimeLimitTraitAlongsideIsRefused() {
        #expect(RunsResticTrait.conflictingTimeLimit(in: [TimeLimitTrait.timeLimit(.minutes(1))]))
        #expect(!RunsResticTrait.conflictingTimeLimit(in: [RunsResticTrait.runsRestic]))
    }
}
