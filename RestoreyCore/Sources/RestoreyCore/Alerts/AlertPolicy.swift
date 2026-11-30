import Foundation

/// The conditions that history alone can raise, for one plan at `now`.
///
/// - `noRecentSuccess`: the last success (or the plan's creation, if it has never succeeded) is more
///   than `plan.noSuccessAlertDays` days old. Skips, pauses and cancellations never reset it, so a
///   machine that is always on battery still ends up telling the user.
/// - `backupFailed`: the newest backup record with a verdict is a failure: `failed`, `interrupted` (the
///   agent died mid-run without saying why: a crash or `kill -9`, R21), `wrongPassword`, `repositoryMissing` or `credentialsUnavailable`.
///   `success`, `unchanged` and `warning` clear it; `paused`, `cancelled`, `skipped`, `locked` and
///   `stoppedBySystem` (the system stopped the agent at logout or shutdown, Ruling R67) carry no verdict
///   and are looked past.
/// - `checkFailed`: the same rule applied to the newest check record.
/// - Either stays raised while it is in `history.activeAlerts` and `recent` holds no verdict for its
///   operation: a failure that has aged out of `recent` was never cleared.
/// - `listingsGrowth`: the newest backup record with a folder-listings figure (`listingsStored`) is flagged
///   (`listingsGrowth`); the next one that isn't clears it, and a backup with no figure neither raises nor clears it.
///   Not a failure verdict: it changes nothing about `lastSuccessAt`, `backupFailed` or retention.
/// - `configurationError`: the plan has been stopped (`stoppedReason`), for example after a wrong password, or its
///   settings fail validation, which only a plan saved by an earlier version can do (a v0.1 plan with a source inside
///   its own repository): such a plan never runs, so without this it would go quiet.
///
/// `fullDiskAccessMissing` and `notificationsOff` are not computed here. The agent raises them from live
/// probes (Tasks 14 and 16), because history cannot know them.
public func activeConditions(history: PlanRunHistory, plan: Plan, now: Date) -> Set<AlertCondition> {
    var conditions: Set<AlertCondition> = []

    let reference = history.lastSuccessAt ?? plan.createdAt
    if now.timeIntervalSince(reference) > TimeInterval(plan.noSuccessAlertDays) * 86_400 {
        conditions.insert(.noRecentSuccess)
    }

    // `recent` is newest first. Only a record with a verdict can raise or clear an alert: a pause, a
    // cancellation, a skip or a lock says nothing about whether the last real attempt worked.
    for (operation, condition) in [(ResticOperation.backup, AlertCondition.backupFailed), (.check, .checkFailed)] {
        if let newest = history.recent.first(where: { $0.operation == operation && $0.outcome.isVerdict }) {
            if newest.outcome.isFailureVerdict { conditions.insert(condition) }
        } else if history.activeAlerts[condition] != nil {
            // The failure has aged out of `recent` (50 records: two days of hourly skips, or a weekly
            // check behind hourly backups) with no verdict since. Nothing has cleared it.
            conditions.insert(condition)
        }
    }

    if history.newestListingsGrowth != nil { conditions.insert(.listingsGrowth) }

    if history.stoppedReason != nil || !plan.validationErrors().isEmpty { conditions.insert(.configurationError) }
    return conditions
}

extension PlanRunHistory {
    /// The growth flagged on the newest backup record that has a folder-listings figure; nil when that record wasn't
    /// flagged or no record has a figure.
    ///
    /// Read from `recent` alone: a flagged record that ages out of it with no figure since clears the alert, with no
    /// carry-over through `activeAlerts` as `backupFailed` has. That is acceptable because the alert is information,
    /// not a failure: a flagged record pushed out of the 50 by records with no figure means no backup since has been
    /// measured (unchanged backups, no ID, a cache that couldn't be read), so nothing says the growth is still
    /// happening, and the next backup that is measured and flagged raises it again at once.
    public var newestListingsGrowth: ListingsGrowth? {
        recent.first { $0.operation == .backup && $0.listingsStored != nil }?.listingsGrowth
    }
}

/// Whether to send a notification for a raised alert now. Timings are measured from the previous
/// notification: at once (nothing sent yet), then after 1 h, then 6 h, then every 24 h.
/// The agent clears an alert's state when its condition clears, so a re-raise starts again at once.
public func shouldNotify(_ state: AlertNotificationState, now: Date) -> Bool {
    guard let last = state.lastNotifiedAt, state.count > 0 else { return true }
    // The clock went backwards: waiting out the gap could take arbitrarily long, so treat it as due.
    if now < last { return true }
    let gap: TimeInterval =
        switch state.count {
        case 1: 3_600
        case 2: 6 * 3_600
        default: 24 * 3_600
        }
    return now.timeIntervalSince(last) >= gap
}

extension RunOutcome {
    /// False for outcomes that say nothing about whether the work succeeded. Also decides
    /// `PlanStatus.latestBackupVerdict`, so the menu's failure line follows `backupFailed`.
    public var isVerdict: Bool {
        switch self {
        case .paused, .cancelled, .skipped, .locked, .stoppedBySystem: false
        default: true
        }
    }

    /// A verdict that the work failed: what raises `backupFailed` and `checkFailed`. A backup that ends this way
    /// also takes away the plan's "Backing up" notification.
    public var isFailureVerdict: Bool {
        switch self {
        case .failed, .interrupted, .wrongPassword, .repositoryMissing, .credentialsUnavailable: true
        default: false
        }
    }
}
