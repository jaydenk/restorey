import Foundation
import Testing
@testable import RestoreyCore

/// Settings → General (UI design §6.1, mockup `v0.1-settings.html`): each line's words and its fix, in the menu's
/// wording where the menu says the same thing.
struct SettingsGeneralTests {
    @Test func fullDiskAccessFixKeepsTheMenusWords() {
        #expect(GeneralAction.openFullDiskAccess.buttonTitle == "Open System Settings")
    }

    private static func hello(notifications: Bool?) -> HelloReply {
        HelloReply(
            agentVersion: "0.1.0", agentBuild: "11", executablePath: "/x", draining: false,
            notificationsAuthorised: notifications)
    }

    /// No hello yet is "unknown", not "never asked": only a hello carrying nil says the agent hasn't asked.
    @Test func turningASwitchOnAsksOnlyWhenNeverAsked() {
        #expect(SettingsGeneral.asksPermission(turningOn: true, authorised: nil))
        #expect(!SettingsGeneral.asksPermission(turningOn: true, authorised: true))
        #expect(!SettingsGeneral.asksPermission(turningOn: true, authorised: false))
        #expect(!SettingsGeneral.asksPermission(turningOn: false, authorised: nil))
    }

    @Test func notifications() {
        #expect(SettingsGeneral.notifications(hello: Self.hello(notifications: true)) == .init("Allowed"))
        #expect(SettingsGeneral.notifications(hello: Self.hello(notifications: false))
            == .init("Off — Restorey can’t alert you", severity: .warning, action: .openNotificationSettings))
        #expect(SettingsGeneral.notifications(hello: Self.hello(notifications: nil))
            == .init("Not asked yet", severity: .warning, action: .askForNotifications))
        #expect(SettingsGeneral.notifications(hello: nil) == .init("Checking…"))
        #expect(GeneralAction.openNotificationSettings.buttonTitle == "Open System Settings")
        #expect(GeneralAction.askForNotifications.buttonTitle == "Allow…")
    }

    @Test func theAgentLineCarriesItsVersion() {
        let hello = HelloReply(
            agentVersion: "0.1.0", agentBuild: "11", executablePath: "/x", draining: false, notificationsAuthorised: true)
        #expect(SettingsGeneral.agent(health: .healthy, hello: hello) == .init("Running · 0.1.0 (11)"))
        #expect(SettingsGeneral.agent(health: .healthy, hello: nil) == .init("Running"))
        #expect(SettingsGeneral.agent(health: .checking, hello: nil) == .init("Connecting…"))
        #expect(SettingsGeneral.agent(health: .updating, hello: hello) == .init("Updating · 0.1.0 (11)"))
        #expect(SettingsGeneral.agent(health: .waitingForUpdate, hello: nil) == .init("Updating"))
        #expect(SettingsGeneral.agent(health: .switchedOff, hello: nil)
            == .init("Switched off — no backups will happen", severity: .error, action: .openLoginItems))
        #expect(SettingsGeneral.agent(health: .notRunning(reachable: false), hello: nil)
            == .init("Not running — no backups will happen", severity: .error, action: .restartAgent))
        // Fix round 1: waiting on a backup under an unreachable agent, short or long, is never "no backups".
        for longWait in [false, true] {
            #expect(SettingsGeneral.agent(health: .waitingForRunningBackup(longWait: longWait), hello: nil)
                == .init("Not answering — a backup is still running", severity: .warning, action: .restartAgent))
        }
        #expect(SettingsGeneral.agent(health: .damaged, hello: nil)
            == .init("Restorey’s installation is damaged — reinstall it from the download", severity: .error))
        #expect(SettingsGeneral.agent(health: .signatureUntrusted, hello: nil)
            == .init("Restorey can’t verify its own signature — reinstall it from the download", severity: .error))
        #expect(SettingsGeneral.agent(health: .failed("Restorey couldn’t register its agent."), hello: nil)
            == .init("Restorey couldn’t register its agent.", severity: .error))
        #expect(GeneralAction.restartAgent.buttonTitle == "Restart Backups")
        #expect(GeneralAction.openLoginItems.buttonTitle == "Open System Settings")
    }

    /// The Logs row's second button, named as the Help menu's item (release design, "Diagnostic report").
    @Test func theLogsRowCreatesADiagnosticReport() {
        #expect(GeneralAction.createDiagnosticReport.buttonTitle == "Create Diagnostic Report…")
    }

    /// The cache row (release design, "Clear restic's cache"): the size as the menu's Diagnostics line gives it.
    @Test func theCacheRowShowsTheMeasuredSize() {
        let au = Locale(identifier: "en_AU")
        #expect(SettingsGeneral.cacheRowLabel == "restic’s cache")
        #expect(SettingsGeneral.cache(bytes: 1_234_567_890, locale: au) == "1.2 GB")
        #expect(SettingsGeneral.cache(bytes: 0, locale: au) == DisplayFormat.size(0, locale: au))
        #expect(SettingsGeneral.cache(bytes: nil, locale: au) == "Not measured yet")
        #expect(SettingsGeneral.clearCacheButtonTitle == "Clear…")
    }

    /// The advanced setting beside the cache row (design of 8 Dec 2026, browsing): Clear removes the listings it keeps.
    @Test func theKeepReadySwitchSaysWhatItCosts() {
        #expect(SettingsGeneral.keepNewBackupsReadyTitle == "Keep new backups ready to browse")
        #expect(SettingsGeneral.keepNewBackupsReadyNote
            == "Reads each backup’s contents when it finishes, about a minute for a home folder, so Restore Files opens it "
                + "at once. Off, a backup’s contents are read the first time you browse it.")
    }

    /// A standard question, not the destructive style: no backup is lost.
    @Test func theClearQuestionSaysWhatItCosts() {
        #expect(SettingsGeneral.clearCacheQuestion.title == "Clear restic’s cache?")
        #expect(SettingsGeneral.clearCacheQuestion.body
            == "Backups aren’t affected. The next backup of each plan downloads its repository’s index and folder listings "
                + "again, which takes longer and, on storage that charges for downloads, costs a little.")
        #expect(SettingsGeneral.clearCacheConfirmTitle == "Clear")
    }

    /// `requiresApproval`: the user switched Restorey off in Login Items, and only they can switch it back on.
    @Test func openAtLogin() {
        #expect(SettingsGeneral.openAtLogin(.enabled) == .init(isOn: true, note: nil))
        #expect(SettingsGeneral.openAtLogin(.notRegistered) == .init(isOn: false, note: nil))
        #expect(SettingsGeneral.openAtLogin(.notFound) == .init(isOn: false, note: nil))
        #expect(SettingsGeneral.openAtLogin(.requiresApproval) == .init(
            isOn: false, note: "Restorey is switched off in System Settings → General → Login Items. Switch it on there."))
    }
}
