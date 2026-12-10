import Foundation
import Synchronization

/// Waits for a `Process` to exit through its `terminationHandler`, which `run(_:)` installs before it starts the
/// process, so an exit that comes at once is still seen. This is how Restorey waits for every process it starts.
///
/// `Process.waitUntilExit()` is never used: called on a background thread it sometimes never returns although the
/// process has exited (measured: 2 in 20,000 runs of a script that exits at once; `docs/build-records/
/// 2026-12-10-waituntilexit-hang/`), and it blocks a thread while it waits. `ProcessExitGuardTests` keeps it out.
///
/// Waiting on `ending` blocks no thread, and cancellation doesn't end it: the caller always learns the real exit.
public final class ProcessExit: Sendable {
    /// How the process ended, read inside the termination handler, where the process has terminated
    /// (`terminationReason` and `terminationStatus` must not be read before then).
    public struct Ending: Sendable, Equatable {
        /// The exit status, or the signal's number when `reason` is `.uncaughtSignal`.
        public var status: Int32
        public var reason: Process.TerminationReason

        public init(status: Int32, reason: Process.TerminationReason) {
            self.status = status
            self.reason = reason
        }

        public var signalled: Bool { reason == .uncaughtSignal }
    }

    private enum State {
        case waiting([CheckedContinuation<Ending, Never>])
        case ended(Ending)
    }

    private let state = Mutex(State.waiting([]))

    private init() {}

    /// Starts `process` with its termination handler already set (any handler it had is replaced). When `run()`
    /// throws, the handler is cleared and the error rethrown: the process never started, so there is no exit to wait
    /// for.
    public static func run(_ process: Process) throws -> ProcessExit {
        let exit = ProcessExit()
        // Foundation calls the handler once, on a queue of its own, after reaping the process.
        process.terminationHandler = { finished in
            exit.record(Ending(status: finished.terminationStatus, reason: finished.terminationReason))
        }
        do {
            try process.run()
        } catch {
            process.terminationHandler = nil
            throw error
        }
        return exit
    }

    /// How the process ended, once it has. Returns at once if it already has; any number of callers may wait.
    public var ending: Ending {
        get async {
            await withCheckedContinuation { continuation in
                let ended = state.withLock { state -> Ending? in
                    switch state {
                    case .ended(let ending): return ending
                    case .waiting(var waiting):
                        waiting.append(continuation)
                        state = .waiting(waiting)
                        return nil
                    }
                }
                if let ended { continuation.resume(returning: ended) }
            }
        }
    }

    private func record(_ ending: Ending) {
        let waiting = state.withLock { state -> [CheckedContinuation<Ending, Never>] in
            guard case .waiting(let waiting) = state else { return [] }
            state = .ended(ending)
            return waiting
        }
        for continuation in waiting { continuation.resume(returning: ending) }
    }
}
