import Foundation
import RestoreyCore

/// The runner's decisions that depend only on their inputs: what maintenance is due, what a record does
/// to a plan's history and alerts, and the reasons shown to the user.
extension PlanRunner {
    /// The maintenance due after a backup that ended `outcome` (spec §5.6, §6.1). Nothing follows a
    /// backup that didn't finish. `forget` follows one that made a snapshot (`.afterEachBackup`) or any
    /// successful one a day after the last forget (`.daily`); `prune` (if enabled) a week after the last
    /// prune, or the plan's creation; `check` a week after the last check. No `unlock` goes before the check: a
    /// routine one could remove another Mac's live lock (`RepositoryLock`), and a check that meets a stale lock ends
    /// `.locked`, which marks the repository for an unlock before its next run (`runStep`). A clock
    /// that went backwards makes a step due rather than leaving it waiting. A backup that couldn't read many more files
    /// than the last (`forgetHeld`, from `forgetHeldBack`) is followed by neither `forget` nor the `prune` that follows
    /// it: `check` stays on its own schedule.
    ///
    /// While the plan's last check failed (`checkFailed` is raised) neither `forget` nor `prune` runs either: the
    /// repository is known to be damaged, an older snapshot may be the only one whose data is whole, and restic's own
    /// advice for a damaged repository is to repair it before removing anything. The weekly check goes on, and the
    /// first that passes clears the alert and lets them run again.
    static func maintenance(
        plan: Plan, history: PlanRunHistory, after outcome: RunOutcome, now: Date, forgetHeld: Bool = false
    ) -> [ResticOperation] {
        let madeSnapshot: Bool
        switch outcome {
        case .success(let snapshotID): madeSnapshot = snapshotID != nil
        case .warning: madeSnapshot = true
        case .unchanged: madeSnapshot = false
        default: return []
        }
        func due(since last: Date?, every interval: TimeInterval) -> Bool {
            guard let last else { return true }
            return now < last || now.timeIntervalSince(last) >= interval
        }
        var steps: [ResticOperation] = []
        if !forgetHeld, history.activeAlerts[.checkFailed] == nil {
            switch plan.forgetCadence {
            case .afterEachBackup: if madeSnapshot { steps.append(.forget(dryRun: false)) }
            case .daily: if due(since: history.lastForgetAt, every: day) { steps.append(.forget(dryRun: false)) }
            }
            if plan.pruneEnabled, due(since: history.lastPruneAt ?? plan.createdAt, every: week) { steps.append(.prune) }
        }
        if due(since: history.lastCheckAt, every: week) { steps.append(.check) }
        return steps
    }

    /// Whether the `forget` after this backup is held back (v0.1.2, TODO L95): the backup is a warning that couldn't read `n`
    /// files, the previous backup that saved data (`previousBackup`, `PlanRunHistory.lastBackupRecord` as it was before
    /// this run's record replaced it) couldn't read `m` (none, if it wasn't a warning), and `n >= 2m && n >= m + 100`. A
    /// source that has gone missing or unreadable would otherwise make retention thin out the good snapshots in favour
    /// of an incomplete one. No previous backup, nothing to compare with: never held. The reason is what the skipped
    /// `forget`'s record carries.
    ///
    /// It is also held back, whatever the counts, after a backup flagged as much smaller than the last complete one
    /// (`shrink`, `BackupShrink`): a folder restic can't open is one unreadable item however much is inside it.
    static func forgetHeldBack(
        after outcome: RunOutcome, previousBackup: RunRecord?, shrink: BackupShrink? = nil
    ) -> SkipReason? {
        if let shrink { return .forgetHeldBackShrunk(files: shrink.files, previous: shrink.previousFiles) }
        guard case .warning(let unreadable) = outcome, let previousBackup else { return nil }
        let previous: Int
        if case .warning(let count) = previousBackup.outcome { previous = count } else { previous = 0 }
        guard unreadable >= 2 * previous, unreadable >= previous + 100 else { return nil }
        return .forgetHeldBack(unreadable: unreadable, previous: previous)
    }

    /// The history fields one record moves.
    static func apply(_ record: RunRecord, stoppedReason: String?, to history: inout PlanRunHistory) {
        let ended = record.endedAt
        switch record.operation {
        case .backup:
            noteAttempt(at: record.startedAt, in: &history)
            history.attemptBeforeRun = nil
            switch record.outcome {
            case .success(let snapshotID):
                history.lastSuccessAt = ended
                if snapshotID != nil { history.lastSnapshotAt = ended }
                history.stoppedReason = nil
            case .unchanged:
                history.lastSuccessAt = ended
                history.stoppedReason = nil
            case .warning:
                // Much smaller than the last complete backup (`BackupShrink`): a snapshot, but not a success.
                if record.shrink == nil { history.lastSuccessAt = ended }
                history.lastSnapshotAt = ended
                history.stoppedReason = nil
            case .wrongPassword, .repositoryMissing, .credentialsUnavailable:
                history.stoppedReason = stoppedReason
            default:
                break
            }
        case .forget(dryRun: false):
            if case .success = record.outcome { history.lastForgetAt = ended }
        case .prune:
            if case .success = record.outcome { history.lastPruneAt = ended }
        case .check:
            switch record.outcome {
            // No verdict, or the check never really ran (the agent died, restic didn't start): check
            // again at the next backup rather than a week later.
            case .paused, .cancelled, .locked, .skipped, .interrupted, .stoppedBySystem: break
            case .failed(let exitCode, _) where exitCode == startFailureExitCode: break
            default: history.lastCheckAt = ended
            }
            // A read-back that passed moves the rotation on; one that didn't is read again by the next check.
            if case .success = record.outcome, let group = record.readBackGroup {
                history.lastReadBackAt = ended
                history.lastReadBackGroup = group
            }
        default:
            break
        }
    }

    /// Every backup attempt moves `lastAttemptAt`, and clears a pause that has run out: an expired
    /// `pausedUntil` would otherwise make the plan due on every tick.
    static func noteAttempt(at date: Date, in history: inout PlanRunHistory) {
        history.lastAttemptAt = date
        if let until = history.pausedUntil, until <= date { history.pausedUntil = nil }
    }

    /// A cancelled backup doesn't move the schedule (owner, 20 Nov 2026): `lastAttemptAt` goes back to the slot the
    /// schedule had, from the attempt before the run (`lastAttemptAfterCancel`).
    static func keepSchedule(after record: RunRecord, attemptBeforeRun: Date?, plan: Plan, in history: inout PlanRunHistory) {
        let interval: TimeInterval
        switch plan.schedule {
        case .interval(let seconds): interval = TimeInterval(seconds)
        }
        history.lastAttemptAt = lastAttemptAfterCancel(
            previousAttempt: attemptBeforeRun, startedAt: record.startedAt, cancelledAt: record.endedAt,
            interval: interval)
    }

    /// Raises (with fresh notification state) or clears the conditions history decides. The probe-driven
    /// ones (`fullDiskAccessMissing`, `notificationsOff`) are left alone.
    static func refreshAlerts(_ history: inout PlanRunHistory, plan: Plan, now: Date) {
        let raised = activeConditions(history: history, plan: plan, now: now)
        for condition in [AlertCondition.backupFailed, .checkFailed, .configurationError, .listingsGrowth, .noRecentSuccess] {
            if raised.contains(condition) {
                if history.activeAlerts[condition] == nil {
                    history.activeAlerts[condition] = AlertNotificationState(raisedAt: now, lastNotifiedAt: nil, count: 0)
                }
            } else {
                history.activeAlerts[condition] = nil
            }
        }
    }

    /// Why a plan can't back up at all, before any condition is checked.
    static func refusal(_ plan: Plan) -> AgentError? {
        let errors = plan.validationErrors()
        if !errors.isEmpty { return .invalidPlan(errors) }
        if plan.recoveryKitConfirmedAt == nil {
            return .recoveryKitNotConfirmed(name: plan.name, setupFinished: plan.setupCompletedAt != nil)
        }
        return nil
    }

    static func stoppedReason(for outcome: RunOutcome, helperFailure: String?) -> String? {
        let base: String
        switch outcome {
        case .wrongPassword: base = "The repository password is wrong"
        case .repositoryMissing: base = "There’s no restic repository at this plan’s address"
        case .credentialsUnavailable: base = keychainUnreadable
        default: return nil
        }
        return joined(base, helperFailure)
    }

    /// A sentence for an outcome, for logs and the app's error messages.
    static func explain(_ outcome: RunOutcome, stoppedReason: String?) -> String {
        if let stoppedReason { return stoppedReason }
        switch outcome {
        case .success(let snapshotID): return snapshotID.map { "Succeeded, snapshot \($0)" } ?? "Succeeded"
        case .unchanged: return "Nothing changed, so restic made no snapshot"
        case .warning(let unreadable): return "Finished, but \(unreadable) files couldn’t be read"
        case .paused: return "Paused"
        case .cancelled: return "Cancelled"
        case .locked: return "Another restic holds the repository’s lock"
        case .interrupted: return "Interrupted"
        case .stoppedBySystem: return "Stopped because the Mac was logging out, restarting or shutting down"
        case .skipped(let reason): return reason.summary
        case .failed(_, let reason): return reason
        case .repositoryMissing, .wrongPassword, .credentialsUnavailable:
            return Self.stoppedReason(for: outcome, helperFailure: nil) ?? "Failed"
        }
    }

    static func joined(_ text: String, _ detail: String?) -> String {
        guard let detail, !detail.isEmpty else { return text }
        var head = text
        while head.hasSuffix(".") { head.removeLast() }
        return "\(head). \(detail)"
    }
}
