import Foundation
import RestoreyCore

/// Posts the agent's notifications. The agent's `Notifier` wraps `UNUserNotificationCenter`; the tests
/// use a fake.
public protocol AlertNotifying: Sendable {
    /// True when the agent may post, false when the user said no, nil when they haven't been asked.
    func authorisationStatus() async -> Bool?
    /// Hands the notification to the system. Throws if it was refused.
    func post(_ alert: AlertContent) async throws
    /// Takes away the notifications with these identifiers, shown or still to be shown.
    func remove(identifiers: [String]) async
}

/// The notification for one raised condition of one plan, in Australian English.
///
/// `identifier` is per plan and condition, so a re-notification replaces the banner before it;
/// `threadIdentifier` is per plan, so a plan's alerts group together. Conditions that belong to the
/// whole agent rather than one plan (Full Disk Access, unreadable settings) use `alert.agent.<name>`
/// and the thread `agent`, so every plan shares one banner.
///
/// A backup starting or finishing (`backupStarted`, `backupFinished`) is an event, not an alert: it uses
/// `event.<plan>`, one identifier per plan, so each replaces the last and hourly backups leave one
/// notification per plan, in the plan's thread beside its alerts.
public struct AlertContent: Sendable, Equatable {
    public var identifier: String
    public var threadIdentifier: String
    public var title: String
    public var body: String
    /// Whether the banner plays the notification sound: problems do, a backup starting or finishing is quiet.
    public var playsSound: Bool

    static let agentThread = "agent"

    /// The one notification for an agent whose `config.json` or `state.json` can't be read: no plan runs.
    public static func loadError(_ message: String) -> AlertContent {
        AlertContent(
            identifier: "alert.agent.loadError", threadIdentifier: agentThread,
            title: "Restorey has stopped — its settings can’t be read", body: message)
    }

    /// "Backing up — Home", "Started at 09:19" (the time as the menu shows it, `DisplayFormat.time`): a backup's restic step has started.
    public static func backupStarted(plan: Plan, at date: Date, calendar: Calendar, locale: Locale) -> AlertContent {
        event(
            plan: plan, title: "Backing up — \(plan.name)",
            body: "Started at \(DisplayFormat.time(date, calendar: calendar, locale: locale))")
    }

    /// "Backed up — Home", for a backup that ended having saved its data (`PlanRunner.savedData`), with the menu's
    /// words for how: "Finished at 09:19", "Nothing new to back up" or "1 file couldn’t be read". Nil for any
    /// other end: a failure is a problem, and a cancel, pause, skip or stop says nothing.
    /// Both are quiet (`playsSound` false): an hourly backup shouldn’t chime.
    public static func backupFinished(plan: Plan, record: RunRecord, calendar: Calendar, locale: Locale) -> AlertContent? {
        let body: String
        // Much smaller than the last complete backup (`BackupShrink`): said as that, never as "Backed up".
        if let shrink = record.shrink {
            return event(plan: plan, title: "Backup incomplete — \(plan.name)", body: shrink.sentence(locale: locale))
        }
        switch record.outcome {
        case .success(snapshotID: .some):
            body = "Finished at \(DisplayFormat.time(record.endedAt, calendar: calendar, locale: locale))"
        case .unchanged: body = "Nothing new to back up"
        case .warning(let unreadable): body = DisplayFormat.unreadableFiles(unreadable)
        default: return nil
        }
        return event(plan: plan, title: "Backed up — \(plan.name)", body: body)
    }

    /// "Unusually large backups — Home": a backup stored folder listings far beyond the plan's usual. A problem, so it
    /// plays the sound, and in the plan's thread beside its other alerts under the condition's identifier.
    public static func listingsGrowth(plan: Plan, growth: ListingsGrowth, locale: Locale) -> AlertContent {
        AlertContent(
            identifier: "alert.\(plan.id.uuidString).\(AlertCondition.listingsGrowth.rawValue)",
            threadIdentifier: "plan.\(plan.id.uuidString)", title: "Unusually large backups — \(plan.name)",
            body: ListingsGrowthText.alertBody(growth, locale: locale))
    }

    /// "Restored 4,646 items to Downloads — Home": a restore from the app has ended (design of 8 Dec 2026), in the
    /// words the Restore Files window uses. Quiet when it went as asked; one that didn't plays the sound. Its own
    /// identifier, so it neither replaces nor is replaced by the plan's backup notifications.
    public static func restoreEnded(plan: Plan, report: RestoreReport, locale: Locale) -> AlertContent {
        let text = RestoreText.ending(report, locale: locale)
        return AlertContent(
            identifier: "restore.\(plan.id.uuidString)", threadIdentifier: "plan.\(plan.id.uuidString)",
            title: "\(text.title) — \(plan.name)", body: text.detail ?? "", playsSound: text.severity != nil)
    }

    /// The identifier a plan's started and finished notifications share.
    public static func eventIdentifier(for planID: UUID) -> String { "event.\(planID.uuidString)" }

    private static func event(plan: Plan, title: String, body: String) -> AlertContent {
        AlertContent(
            identifier: eventIdentifier(for: plan.id), threadIdentifier: "plan.\(plan.id.uuidString)", title: title,
            body: body, playsSound: false)
    }

    private init(identifier: String, threadIdentifier: String, title: String, body: String, playsSound: Bool = true) {
        self.identifier = identifier
        self.threadIdentifier = threadIdentifier
        self.title = title
        self.body = body
        self.playsSound = playsSound
    }

    /// Nil for `notificationsOff`, which can't be delivered as a notification.
    /// - Parameter checkInStatus: the HTTP status that raised `checkInRejected`, if the agent still knows it.
    /// - Parameter locale: how `listingsGrowth` writes its sizes. Nil for it too when history holds no flagged backup.
    public init?(
        condition: AlertCondition, plan: Plan, history: PlanRunHistory, now: Date, checkInStatus: Int? = nil,
        locale: Locale = .current
    ) {
        let name = plan.name
        var agentWide = false
        switch condition {
        case .backupFailed:
            title = "Backup failed — \(name)"
            body = Self.reason(of: .backup, in: history) ?? "The last backup didn’t finish."
        case .checkFailed:
            title = "Repository check failed — \(name)"
            body = Self.reason(of: .check, in: history) ?? "restic found a problem when it checked the repository."
        case .checkInRejected:
            title = "Check-in URL rejected — \(name)"
            let answer = checkInStatus.map { "returned HTTP \($0)" } ?? "rejected the last ping"
            body = "The monitoring service \(answer), so it won’t alert you if backups stop. Check the URL in this plan’s settings."
        case .configurationError:
            title = "\(name) has stopped — \(history.stopReason(for: plan) ?? "a setting needs fixing")"
            body = "Backups of this plan won’t run until it’s fixed in Restorey."
        case .fullDiskAccessMissing:
            title = "Full Disk Access is missing — Restorey can’t read your files"
            body = "Backups can’t run until Restorey is turned on in System Settings › Privacy & Security › Full Disk Access."
            agentWide = true
        case .noRecentSuccess:
            let reference = history.lastSuccessAt ?? plan.createdAt
            let days = max(plan.noSuccessAlertDays, Int(now.timeIntervalSince(reference) / 86_400))
            let span = days == 1 ? "1 day" : "\(days) days"
            title = "No backup in \(span) — \(name)"
            body = history.lastSuccessAt == nil
                ? "This plan hasn’t finished a backup since it was set up. Open Restorey to see why."
                : "This plan hasn’t finished a backup for \(span). Open Restorey to see why."
        case .listingsGrowth:
            guard let growth = history.newestListingsGrowth else { return nil }
            self = .listingsGrowth(plan: plan, growth: growth, locale: locale)
            return
        case .notificationsOff:
            return nil
        }
        identifier = agentWide ? "alert.agent.\(condition.rawValue)" : "alert.\(plan.id.uuidString).\(condition.rawValue)"
        threadIdentifier = agentWide ? Self.agentThread : "plan.\(plan.id.uuidString)"
        playsSound = true
    }

    /// Why the newest failed `operation` failed, as the runner explains it.
    private static func reason(of operation: ResticOperation, in history: PlanRunHistory) -> String? {
        guard let record = history.recent.first(where: { $0.operation == operation && $0.outcome.isFailureVerdict }) else {
            return nil
        }
        let reason = PlanRunner.explain(record.outcome, stoppedReason: nil)
        return reason.isEmpty ? nil : reason
    }
}
