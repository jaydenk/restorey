import RestoreyCore
import Synchronization

/// The latest network path, as the agent's `NWPathMonitor` reports it, and the waits for it to be
/// satisfied. The monitor stays in the agent and feeds `update(_:)`; this is the state machine.
///
/// Until the first update the path is unknown, which is neither online nor offline: a wait doesn't
/// return for it, and the scheduler waits (at most two minutes) before its first tick rather than
/// recording a "no network" skip on a path nobody has looked at yet.
public final class NetworkPath: Sendable {
    private struct State {
        /// Nil until the first update.
        var current: NetworkState?
        var nextID = 0
        var waiters: [Int: CheckedContinuation<Void, Never>] = [:]
    }

    private let lock = Mutex(State())

    public init() {}

    /// The latest reported path, or nil before the first update.
    public var current: NetworkState? { lock.withLock { $0.current } }

    /// What `preflight` sees. An unknown path is unsatisfied: a run only gets here before the first
    /// update if the scheduler's start-up wait timed out.
    public var forPreflight: NetworkState { current ?? .unsatisfied }

    /// How many waits are in progress. For tests.
    var waiterCount: Int { lock.withLock { $0.waiters.count } }

    /// What an update means for plans skipped for the network.
    public enum Change: Sendable, Equatable {
        /// The network has come back: the path was unsatisfied and now is satisfied (Ruling R60).
        case restored
        /// The path stayed satisfied but is a different one: constrained, expensive or its interface changed.
        case changed
    }

    /// Records a new path. A satisfied one wakes every wait.
    /// - Returns: true when the network has come back: the path was unsatisfied and now is satisfied
    ///   (Ruling R60). Not for the first update (unknown to satisfied: start-up already waits for the
    ///   network), and not for a satisfied path that changes only whether it is constrained or expensive.
    @discardableResult
    public func update(_ state: NetworkState) -> Bool {
        record(state) == .restored
    }

    /// Records a new path, as `update` does, and says what it means for plans skipped for the network: nil for the
    /// first update, for going offline and for a path that is the same as before.
    @discardableResult
    public func record(_ state: NetworkState) -> Change? {
        let (woken, change) = lock.withLock { locked -> ([CheckedContinuation<Void, Never>], Change?) in
            let previous = locked.current
            locked.current = state
            guard state != .unsatisfied else { return ([], nil) }
            defer { locked.waiters.removeAll() }
            let change: Change? =
                switch previous {
                case nil: nil
                case .unsatisfied?: .restored
                case let before?: before == state ? nil : .changed
                }
            return (Array(locked.waiters.values), change)
        }
        for waiter in woken { waiter.resume() }
        return change
    }

    /// Returns once the path is satisfied (at once if it already is), or when the waiting task is
    /// cancelled. An unknown path is waited on.
    public func waitUntilSatisfied() async {
        let id = lock.withLock { locked in
            locked.nextID += 1
            return locked.nextID
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let ready = lock.withLock { locked in
                    if Task.isCancelled { return true }
                    if let current = locked.current, current != .unsatisfied { return true }
                    locked.waiters[id] = continuation
                    return false
                }
                if ready { continuation.resume() }
            }
        } onCancel: {
            lock.withLock { $0.waiters.removeValue(forKey: id) }?.resume()
        }
    }
}

/// Whether the Mac is on battery, as the agent's power-source notification reports it: `update` says when mains power
/// has come back, so the scheduler can run the plans it skipped for the battery. The notification stays in the agent.
public final class PowerSourceWatch: Sendable {
    /// Nil until the first reading.
    private let onBattery = Mutex<Bool?>(nil)

    public init() {}

    /// Records a reading.
    /// - Returns: true when the Mac was on battery and now isn't. Not for the first reading, and not for a reading
    ///   that only repeats the last (the notification also fires as the charge changes).
    @discardableResult
    public func update(onBattery now: Bool) -> Bool {
        onBattery.withLock { last in
            defer { last = now }
            return last == true && !now
        }
    }
}
