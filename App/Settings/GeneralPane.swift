import AppKit
import RestoreyCore
import SwiftUI

/// Settings → General (UI design §6.1, mockup `v0.1-settings.html`): open at login and Full Disk Access with their
/// fixes, the background agent and its version, the logs folder with Create Diagnostic Report…, restic's cache with
/// Clear… and, beside it, "Keep new backups ready to browse", and the note shown while the menu bar icon is hidden. The
/// words are `SettingsGeneral`'s. The notifications permission is in Settings → Notifications.
///
/// What the user can change elsewhere (Login Items, Full Disk Access in System Settings) is read again whenever
/// Restorey comes back to the front.
struct GeneralPane: View {
    let context: SettingsContext
    @Bindable var state: ShellState
    @State private var loginStatus: AgentServiceStatus?
    @State private var loginError: String?
    /// A clear of restic's cache is in flight: its button is disabled.
    @State private var clearingCache = false
    /// The agent's sentence when it refused or failed the last clear, shown under the row.
    @State private var cacheClearError: String?
    /// What "Keep new backups ready to browse" was set to and not yet saved; nil when it shows what the agent has.
    @State private var keepReadyWanted: Bool?
    @State private var savingKeepReady = false
    /// The agent's sentence when it refused or failed the last save of the switch.
    @State private var keepReadyError: String?

    private var supervisor: AgentSupervisor { context.supervisor }

    var body: some View {
        Form {
            if state.statusItemHidden {
                Label(statusItemHiddenNote, systemImage: "menubar.rectangle")
                    .fixedSize(horizontal: false, vertical: true)
            }
            // While it is missing, Full Disk Access is a section of its own with the tile, the why and the button
            // across the form's width (Task 17c, P6), and first, since backups miss folders until it is fixed; once on
            // (or while checking), it is one row with the others.
            if fullDiskAccess == .missing {
                Section("Full Disk Access") {
                    fullDiskAccessBlock
                }
            }
            Section {
                openAtLogin
                if fullDiskAccess != .missing {
                    LabeledContent("Full Disk Access") { fullDiskAccessBlock }
                }
                LabeledContent("Backups in the background") {
                    LineView(line: SettingsGeneral.agent(health: supervisor.health, hello: supervisor.lastHello),
                             perform: perform)
                }
                LabeledContent("Logs") {
                    HStack {
                        Button("Show in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([supervisor.identity.logsDirectory()])
                        }
                        Button(GeneralAction.createDiagnosticReport.buttonTitle) { perform(.createDiagnosticReport) }
                    }
                }
                LabeledContent(SettingsGeneral.cacheRowLabel) { resticCache }
                // Beside the cache row, since Clear… removes the listings this keeps.
                keepNewBackupsReady
            }
        }
        .formStyle(.grouped)
        .task { await refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await refresh() }
        }
    }

    private var fullDiskAccess: FullDiskAccessGuide.State {
        FullDiskAccessGuide.State(missing: supervisor.lastKnownStatus?.fdaMissing)
    }

    private var fullDiskAccessBlock: some View {
        FullDiskAccessBlock(state: fullDiskAccess, openSettings: { perform(.openFullDiskAccess) })
    }

    /// The size the agent last measured, Clear… (disabled while a clear is in flight) and, under them, why the last
    /// clear didn't happen.
    private var resticCache: some View {
        VStack(alignment: .trailing, spacing: 4) {
            HStack(spacing: 8) {
                Text(SettingsGeneral.cache(bytes: (supervisor.status ?? supervisor.lastKnownStatus)?.resticCacheBytes))
                if clearingCache { ProgressView().controlSize(.small) }
                Button(SettingsGeneral.clearCacheButtonTitle, action: clearResticCache)
                    .disabled(clearingCache)
            }
            if let cacheClearError {
                SeverityText(cacheClearError)
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Asks first, in a standard alert (not the destructive style: no backup is lost), then has the agent clear. Its
    /// reply is a status, which reaches the supervisor, so the row shows the new size. Once cleared, the backup tree the
    /// app keeps in memory for Restore Files goes too (an open Restore Files window keeps showing what it has).
    private func clearResticCache() {
        let question = NSAlert()
        question.alertStyle = .informational
        question.messageText = SettingsGeneral.clearCacheQuestion.title
        question.informativeText = SettingsGeneral.clearCacheQuestion.body
        question.addButton(withTitle: SettingsGeneral.clearCacheConfirmTitle)
        question.addButton(withTitle: "Cancel")
        guard WindowActivation.runModal(question) == .alertFirstButtonReturn else { return }
        clearingCache = true
        cacheClearError = nil
        Task {
            switch await supervisor.connection.clearResticCache() {
            case .success: context.resticCacheCleared()
            case .failure(let error): cacheClearError = error.description
            }
            clearingCache = false
        }
    }

    /// The status the switch follows: nil until the agent has sent one carrying the restore settings.
    private var savedRestore: RestoreSettings? { (supervisor.status ?? supervisor.lastKnownStatus)?.restore }

    private var keepNewBackupsReady: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(SettingsGeneral.keepNewBackupsReadyTitle, isOn: Binding(
                get: { keepReadyWanted ?? savedRestore?.keepNewBackupsReady ?? false },
                set: { on in Task { await setKeepNewBackupsReady(on) } }))
                // Named for VoiceOver, as the open-at-login switch is (live finding 4).
                .accessibilityLabel(SettingsGeneral.keepNewBackupsReadyTitle)
                .disabled(savedRestore == nil || supervisor.health != .healthy)
            Text(SettingsGeneral.keepNewBackupsReadyNote).explanatoryNote()
            if let keepReadyError {
                SeverityText(keepReadyError, severity: .warning, font: .callout)
            }
        }
    }

    /// Saves at once, as Settings → Notifications does: a change made while a save is in flight is kept on screen and
    /// sent when that returns, so the agent ends with the last. A failure puts the switch back to what the agent has,
    /// with its sentence.
    private func setKeepNewBackupsReady(_ on: Bool) async {
        guard on != (keepReadyWanted ?? savedRestore?.keepNewBackupsReady ?? false) else { return }
        keepReadyError = nil
        keepReadyWanted = on
        guard !savingKeepReady else { return }
        savingKeepReady = true
        defer { savingKeepReady = false }
        while let wanted = keepReadyWanted {
            var settings = savedRestore ?? .defaults
            settings.keepNewBackupsReady = wanted
            switch await supervisor.connection.saveRestoreSettings(settings) {
            case .success:
                if keepReadyWanted == wanted { keepReadyWanted = nil }
            case .failure(let failure):
                keepReadyWanted = nil
                keepReadyError = FormValidation.sentence(failure.description)
            }
        }
    }

    @ViewBuilder private var openAtLogin: some View {
        let login = SettingsGeneral.openAtLogin(loginStatus ?? context.loginItem.status)
        VStack(alignment: .leading, spacing: 4) {
            Toggle("Open at login", isOn: Binding(get: { login.isOn }, set: setOpenAtLogin))
                // In a grouped form the switch's own label is drawn apart from it, and VoiceOver read the switch as
                // "0" (live finding 4).
                .accessibilityLabel("Open at login")
            if let note = login.note {
                HStack(alignment: .firstTextBaseline) {
                    Text(note).explanatoryNote()
                    Button(GeneralAction.openLoginItems.buttonTitle) { context.loginItem.openLoginItems() }
                        .controlSize(.small)
                }
            }
            if let loginError {
                SeverityText(loginError)
            }
        }
    }

    /// Registers or unregisters, then reads the status again: switching on while the user has Restorey switched
    /// off in Login Items leaves it `requiresApproval`, and the switch must show that, not what was asked.
    private func setOpenAtLogin(_ on: Bool) {
        do {
            try context.loginItem.setEnabled(on)
            loginError = nil
        } catch {
            loginError = "Restorey couldn’t change Open at login: \(error.localizedDescription)"
        }
        loginStatus = context.loginItem.status
    }

    private func refresh() async {
        loginStatus = context.loginItem.status
        // Each reply reaches the supervisor, which the lines read.
        _ = await supervisor.connection.probeFullDiskAccess()
        await supervisor.refreshHello()
    }

    private func perform(_ action: GeneralAction) {
        Task { await GeneralActionRunner.run(action, supervisor: supervisor) }
    }
}

/// What a General or Notifications line's button does.
@MainActor
enum GeneralActionRunner {
    /// Returns once the action is done: for the notifications permission, once the question is answered and the
    /// line can read the answer.
    static func run(_ action: GeneralAction, supervisor: AgentSupervisor) async {
        switch action {
        case .openFullDiskAccess:
            NSWorkspace.shared.open(StatusItemController.fullDiskAccessURL)
        case .askForNotifications:
            _ = await supervisor.connection.requestNotificationPermission()
            await supervisor.refreshHello()
        case .openNotificationSettings:
            // The agent posts the notifications, so it is the app to turn them on for.
            if let url = StatusItemController.notificationsURL(bundleID: supervisor.identity.agentBundleID) {
                NSWorkspace.shared.open(url)
            }
        case .restartAgent:
            supervisor.restartAgent()
        case .openLoginItems:
            supervisor.openLoginItems()
        case .createDiagnosticReport:
            await DiagnosticReportFlow.run(supervisor: supervisor)
        }
    }
}

/// A General or Notifications line: its severity’s symbol, its words and its fix’s button.
struct LineView: View {
    let line: SettingsGeneral.Line
    var busy = false
    let perform: (GeneralAction) -> Void

    var body: some View {
        HStack(spacing: 8) {
            if let severity = line.severity { SeverityIcon(severity: severity) }
            Text(line.value)
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
            if busy { ProgressView().controlSize(.small) }
            if let action = line.action {
                Button(action.buttonTitle) { perform(action) }
                    .disabled(busy)
            }
        }
    }
}
