import Foundation
import RestoreyCore
import Synchronization

/// One in-flight run's interrupt request and the restic process it currently has, so `pause` reaches
/// whichever step (backup, maintenance, init, adopt) is running, or stops the next one starting.
final class RunHandle: Sendable {
    private struct State {
        var intent: InterruptIntent?
        var process: ResticProcess?
        var backupStepDone = false
    }

    private let state = Mutex(State())

    /// The run is a backup (scheduled or Back Up Now), not a one-off action (create, adopt, probe) or an unlock.
    let isBackup: Bool

    init(isBackup: Bool = false) {
        self.isBackup = isBackup
    }

    var intent: InterruptIntent? { state.withLock { $0.intent } }

    /// A backup whose backup step is still under way and hasn't been asked to stop (pause, delete, system stop,
    /// update). Its maintenance afterwards (forget, prune, check) doesn't count: that isn't the backup a caller
    /// asking for one wants.
    var isLiveBackup: Bool {
        state.withLock { isBackup && $0.intent == nil && !$0.backupStepDone }
    }

    /// The backup step has ended (its record is committed); what follows is maintenance.
    func backupStepEnded() {
        state.withLock { $0.backupStepDone = true }
    }

    /// The restic process the run currently has, if any.
    var process: ResticProcess? { state.withLock { $0.process } }

    /// Records the request and returns the process to interrupt, or nil when there is none or the run is
    /// already being stopped: the first request wins, so a Cancel after a pause leaves the run `.paused` (and
    /// a second SIGINT would make restic stop without removing its lock).
    func request(_ intent: InterruptIntent) -> ResticProcess? {
        requestStop(intent).process
    }

    /// `request`, also saying whether the request was taken (`accepted`): false when the run was already being
    /// stopped. A request taken before restic has started stops the step from starting, with no process to return.
    func requestStop(_ intent: InterruptIntent) -> (accepted: Bool, process: ResticProcess?) {
        state.withLock { state in
            guard state.intent == nil else { return (false, nil) }
            state.intent = intent
            return (true, state.process)
        }
    }

    /// Makes `process` the one to interrupt and returns any request already made, which the caller
    /// passes on before running it (restic then never starts).
    func attach(_ process: ResticProcess) -> InterruptIntent? {
        state.withLock { state in
            state.process = process
            return state.intent
        }
    }

    func detach() {
        state.withLock { $0.process = nil }
    }
}

/// A step's run log. Without a writer (the log couldn't be created) every line counts as dropped, so
/// the record says the log is incomplete instead of silently having none.
final class StepLog: Sendable {
    let writer: RunLogWriter?
    private let missed = Atomic<Int>(0)

    init(writer: RunLogWriter?) {
        self.writer = writer
    }

    func line(_ text: String) {
        if let writer { writer.line(text) } else { missed.add(1, ordering: .relaxed) }
    }

    var droppedLineCount: Int { (writer?.droppedLineCount ?? 0) + missed.load(ordering: .relaxed) }

    func close() { writer?.close() }

    /// The lines written for one restic message in a step running `operation`. `forget`'s reply (one JSON
    /// line holding every kept and removed snapshot in full) becomes one summary line per group: kept 400
    /// days, the raw reply made an hourly plan's logs grow by gigabytes. A reply that can't be read is
    /// noted by its size, still without the JSON.
    static func lines(for message: ResticMessage, operation: ResticOperation) -> [String] {
        if case .forget(let dryRun) = operation, case .unparseable(let line) = message, ForgetReport.isReport(line) {
            guard let groups = try? ForgetReport.groups(from: line) else {
                return ["restic's forget reply couldn't be read, so it is left out of this log (\(line.utf8.count) bytes)"]
            }
            return groups.isEmpty ? ["Forget: no snapshots of this plan to keep or remove"] : groups.map { $0.summary(dryRun: dryRun) }
        }
        return text(for: message).map { [$0] } ?? []
    }

    /// The text written for one restic message. Progress lines are left out: they arrive twice a second
    /// and the UI already shows them.
    static func text(for message: ResticMessage) -> String? {
        switch message {
        case .status, .verboseStatus, .restoreStatus:
            return nil
        case .restoreSummary(let s):
            return "Summary: restored \(s.filesRestored) of \(s.totalFiles) items, \(s.bytesRestored) of \(s.totalBytes) bytes"
        case .summary(let s):
            return "Summary: \(s.filesNew) new, \(s.filesChanged) changed and \(s.filesUnmodified) unchanged files, "
                + "\(s.dataAdded) bytes added, snapshot \(s.snapshotID ?? "none (nothing changed)")"
                + (s.totalDuration > 0 ? ", took \(BackupTimeline.elapsed(s.totalDuration))" : "")
        case .error(let e):
            var text = "Error: \(e.message)"
            if let item = e.item { text += " (\(item))" }
            if let during = e.during { text += " during \(during)" }
            return text
        case .exitError(let code, let message):
            return "Fatal (\(code)): \(message)"
        case .checkSummary(let c):
            return "Check summary: \(c.numErrors) errors"
                + (c.brokenPacks.map { ", broken packs \($0.joined(separator: ", "))" } ?? "")
                + (c.suggestRepairIndex ? ", repair index suggested" : "")
                + (c.suggestPrune ? ", prune suggested" : "")
        case .unknown(let type):
            return "restic message: \(type)"
        case .unparseable(let line):
            return line
        }
    }
}

/// Feeds a running backup's progress to `AgentState.updateRun` in arrival order without blocking
/// restic's drain thread. The "retrying" text (Ruling R14) is the latest stderr line containing
/// "retrying", redacted, and is cleared by the next status line. restic's `scan_finished` line (Task 16e) marks the
/// progress as one whose totals are final: it may arrive before the first status, so it is remembered for the ones
/// after it.
///
/// With an `estimate` (the backup runs with `--no-scan`, `ResticContext.backupEstimate`) restic reports no totals and
/// no such line: each status gets its totals, percentage and time left from the estimate instead
/// (`BackupStatus.estimated`).
///
/// Each status is stamped with what `additions` has counted by then (`BackupStatus.bytesAdded`), on the drain thread as
/// it is sent, so it goes with that status however late the state takes it.
final class ProgressFeed: Sendable {
    private let additions: BiggestAdditionsCollector?
    private let continuation: AsyncStream<ResticMessage>.Continuation
    private let consumer: Task<Void, Never>

    init(
        state: AgentState, planID: UUID, redactor: Redactor, estimate: BackupSize? = nil,
        additions: BiggestAdditionsCollector? = nil
    ) {
        self.additions = additions
        let (stream, continuation) = AsyncStream<ResticMessage>.makeStream()
        self.continuation = continuation
        let started = ContinuousClock.now
        consumer = Task {
            var progress: BackupStatus?
            var retrying: String?
            var scanFinished = false
            for await message in stream {
                switch message {
                case .status(var status):
                    if let estimate {
                        status = status.estimated(against: estimate, elapsed: (ContinuousClock.now - started) / .seconds(1))
                    } else {
                        status.scanFinished = scanFinished
                    }
                    progress = status
                    retrying = nil
                case .verboseStatus(let item?) where item.isScanFinished:
                    scanFinished = true
                    // Nothing to show until a status has arrived to carry it.
                    guard progress != nil else { continue }
                    progress?.scanFinished = true
                case .unparseable(let line):
                    retrying = redactor.redact(line)
                default:
                    continue
                }
                await state.updateRun(planID: planID, progress: progress, retrying: retrying)
            }
        }
    }

    /// Cheap and non-blocking: safe on the drain thread.
    func send(_ message: ResticMessage) {
        switch message {
        case .status(var status):
            status.bytesAdded = additions?.bytesAdded
            continuation.yield(.status(status))
        case .verboseStatus(let item?) where item.isScanFinished:
            continuation.yield(message)
        case .unparseable(let line) where line.localizedCaseInsensitiveContains("retrying"):
            continuation.yield(message)
        default:
            break
        }
    }

    /// Waits until every message sent so far has reached the state.
    func finish() async {
        continuation.finish()
        await consumer.value
    }
}

/// Feeds a running restore's progress to `AgentState.updateRestore` in arrival order without blocking restic's drain
/// thread, as `ProgressFeed` does for a backup. restic's first lines, before anything is restored, carry only the
/// totals and arrive as a plain `.status` (`ResticMessageParser`).
final class RestoreFeed: Sendable {
    private let continuation: AsyncStream<RestoreStatus>.Continuation
    private let consumer: Task<Void, Never>

    init(state: AgentState, planID: UUID) {
        let (stream, continuation) = AsyncStream<RestoreStatus>.makeStream(bufferingPolicy: .bufferingNewest(1))
        self.continuation = continuation
        consumer = Task {
            for await status in stream { await state.updateRestore(planID: planID, progress: status) }
        }
    }

    /// Cheap and non-blocking: safe on the drain thread.
    func send(_ message: ResticMessage) {
        switch message {
        case .restoreStatus(let status): continuation.yield(status)
        case .status(let status):
            continuation.yield(RestoreStatus(
                percentDone: status.percentDone, totalFiles: status.totalFiles, filesRestored: 0,
                totalBytes: status.totalBytes, bytesRestored: 0, secondsElapsed: status.secondsElapsed))
        default: break
        }
    }

    /// Waits until the last status sent has reached the state.
    func finish() async {
        continuation.finish()
        await consumer.value
    }
}


/// The lines restic printed that `collect` matched, for a step that reads restic's stdout (adopt).
final class LineCollector: Sendable {
    private let lines = Mutex<[String]>([])
    private let matches: @Sendable (String) -> Bool

    init(matching: @escaping @Sendable (String) -> Bool) {
        matches = matching
    }

    func collect(_ message: ResticMessage) {
        guard case .unparseable(let line) = message, matches(line) else { return }
        lines.withLock { $0.append(line) }
    }

    var last: String? { lines.withLock { $0.last } }

    var all: [String] { lines.withLock { $0 } }
}
