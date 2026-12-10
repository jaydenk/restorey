import Foundation

/// A fix Settings → General offers beside a line.
public enum GeneralAction: Sendable, Equatable {
    case openFullDiskAccess
    /// Notifications have never been asked for: the agent asks (it posts them).
    case askForNotifications
    /// Notifications were refused: only System Settings can turn them on.
    case openNotificationSettings
    case restartAgent
    case openLoginItems
    /// The Logs row's second button: the Help menu's "Create Diagnostic Report…" (`DiagnosticReport`).
    case createDiagnosticReport

    /// The menu's words for the same fixes (`BannerAction.buttonTitle`).
    public var buttonTitle: String {
        switch self {
        case .openFullDiskAccess: BannerAction.openFullDiskAccess.buttonTitle
        case .askForNotifications: "Allow…"
        case .openNotificationSettings: BannerAction.turnOnNotifications.buttonTitle
        case .restartAgent: BannerAction.restartAgent.buttonTitle
        case .openLoginItems: BannerAction.openLoginItems.buttonTitle
        case .createDiagnosticReport: DiagnosticReport.menuItemTitle
        }
    }
}

/// What Settings → General shows (UI design §6.1, mockup `v0.1-settings.html`): notifications and the background
/// agent (Full Disk Access is `FullDiskAccessGuide`'s), each with its fix, the open-at-login switch, and restic's cache
/// with its Clear… question. Pure; the pane reads the agent and
/// `SMAppService` and does the fixes.
public enum SettingsGeneral {
    public struct Line: Sendable, Equatable {
        public var value: String
        public var severity: Severity?
        public var action: GeneralAction?

        public init(_ value: String, severity: Severity? = nil, action: GeneralAction? = nil) {
            self.value = value
            self.severity = severity
            self.action = action
        }
    }

    public struct LoginSwitch: Sendable, Equatable {
        public var isOn: Bool
        /// Shown under the switch when the user switched Restorey off in Login Items (`requiresApproval`).
        public var note: String?

        public init(isOn: Bool, note: String?) {
            self.isOn = isOn
            self.note = note
        }
    }

    /// The agent's answer from the notification centre (`HelloReply.notificationsAuthorised`). No hello yet is
    /// unknown; a hello with no answer means the agent has never asked.
    public static func notifications(hello: HelloReply?) -> Line {
        guard let hello else { return Line("Checking…") }
        switch hello.notificationsAuthorised {
        case true?: return Line("Allowed")
        case false?: return Line("Off — Restorey can’t alert you", severity: .warning, action: .openNotificationSettings)
        case nil: return Line("Not asked yet", severity: .warning, action: .askForNotifications)
        }
    }

    /// Turning a notification switch on asks macOS for permission only when it has never been asked
    /// (`HelloReply.notificationsAuthorised == nil`); a refusal is the permission line's to fix.
    public static func asksPermission(turningOn: Bool, authorised: Bool?) -> Bool {
        turningOn && authorised == nil
    }

    /// "Running · 0.1.0 (11)": the supervisor's health and the version from the last hello.
    public static func agent(health: AgentHealthState, hello: HelloReply?) -> Line {
        let version = hello.map { " · \($0.agentVersion) (\($0.agentBuild))" } ?? ""
        switch health {
        case .healthy: return Line("Running" + version)
        case .checking: return Line("Connecting…")
        case .updating, .waitingForUpdate: return Line("Updating" + version)
        case .switchedOff:
            return Line("Switched off — no backups will happen", severity: .error, action: .openLoginItems)
        case .notRunning:
            return Line("Not running — no backups will happen", severity: .error, action: .restartAgent)
        case .waitingForRunningBackup:
            // A restic runs under the agent, so backups are happening (fix round 1).
            return Line("Not answering — a backup is still running", severity: .warning, action: .restartAgent)
        case .damaged:
            return Line("Restorey’s installation is damaged — reinstall it from the download", severity: .error)
        case .signatureUntrusted:
            return Line("Restorey can’t verify its own signature — reinstall it from the download", severity: .error)
        case .failed(let sentence):
            return Line(sentence, severity: .error)
        }
    }

    // MARK: restic's cache (release design, "Clear restic's cache")

    public static let cacheRowLabel = "restic’s cache"
    public static let clearCacheButtonTitle = "Clear…"
    public static let clearCacheConfirmTitle = "Clear"

    /// "1.2 GB": the size the agent last measured (`AgentStatus.resticCacheBytes`), or that it hasn't been yet.
    public static func cache(bytes: Int64?, locale: Locale = .current) -> String {
        guard let bytes else { return "Not measured yet" }
        return DisplayFormat.size(bytes, locale: locale)
    }

    /// The standard (not destructive) question before clearing: no backup is lost, but the next ones download more.
    public static let clearCacheQuestion = (
        title: "Clear restic’s cache?",
        body: "Backups aren’t affected. The next backup of each plan downloads its repository’s index and folder listings "
            + "again, which takes longer and, on storage that charges for downloads, costs a little.")

    // MARK: Keeping new backups ready to browse (design of 8 Dec 2026, browsing)

    /// The switch beside the cache row, since Clear… removes the listings it keeps (`RestoreSettings.keepNewBackupsReady`).
    public static let keepNewBackupsReadyTitle = "Keep new backups ready to browse"
    public static let keepNewBackupsReadyNote =
        "Reads each backup’s contents when it finishes, about a minute for a home folder, so Restore Files opens it at once. "
        + "Off, a backup’s contents are read the first time you browse it."

    /// Open at login is on only while `SMAppService.mainApp` is enabled (`loginItemIsEnabled`).
    public static func openAtLogin(_ status: AgentServiceStatus) -> LoginSwitch {
        LoginSwitch(
            isOn: loginItemIsEnabled(status),
            note: status == .requiresApproval
                ? "Restorey is switched off in System Settings → General → Login Items. Switch it on there." : nil)
    }
}
