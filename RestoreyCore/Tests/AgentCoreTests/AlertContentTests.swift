import Foundation
import Testing
@testable import AgentCore
import RestoreyCore

struct AlertContentTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func plan(created: Date? = nil) -> Plan {
        Plan.newHotPlan(
            name: "Home", repository: .raw(repository: "/Volumes/Backup/restic", environmentNames: []),
            origin: .created, hostLabel: "mac", sources: ["/Users/me/Documents"], exclusions: [],
            now: created ?? now)
    }

    private func record(_ operation: ResticOperation, _ outcome: RunOutcome, planID: UUID) -> RunRecord {
        RunRecord(
            id: UUID(), planID: planID, operation: operation, trigger: .scheduled, startedAt: now, endedAt: now,
            outcome: outcome, summary: nil, logFile: "")
    }

    private func content(_ condition: AlertCondition, plan: Plan, history: PlanRunHistory = PlanRunHistory()) -> AlertContent? {
        AlertContent(condition: condition, plan: plan, history: history, now: now)
    }

    @Test func backupFailedCarriesTheReason() throws {
        let plan = plan()
        var history = PlanRunHistory()
        history.record(record(.backup, .failed(exitCode: 1, reason: "Fatal: unable to open repository"), planID: plan.id))
        history.record(record(.backup, .skipped(.onBattery), planID: plan.id))
        let alert = try #require(content(.backupFailed, plan: plan, history: history))
        #expect(alert.title == "Backup failed — Home")
        #expect(alert.body == "Fatal: unable to open repository")
    }

    @Test func backupFailedWithoutARecordStillSaysSomething() throws {
        let alert = try #require(content(.backupFailed, plan: plan()))
        #expect(alert.title == "Backup failed — Home")
        #expect(!alert.body.isEmpty)
    }

    @Test func checkFailed() throws {
        let plan = plan()
        var history = PlanRunHistory()
        history.record(record(.check, .failed(exitCode: 1, reason: "Pack 1a2b is damaged"), planID: plan.id))
        let alert = try #require(content(.checkFailed, plan: plan, history: history))
        #expect(alert.title == "Repository check failed — Home")
        #expect(alert.body == "Pack 1a2b is damaged")
    }

    @Test func configurationError() throws {
        var history = PlanRunHistory()
        history.stoppedReason = "The repository password is wrong"
        let alert = try #require(content(.configurationError, plan: plan(), history: history))
        #expect(alert.title == "Home has stopped — The repository password is wrong")
        #expect(!alert.body.isEmpty)
    }

    /// One banner for the whole agent, however many plans are missing it.
    @Test func fullDiskAccessMissing() throws {
        let alert = try #require(content(.fullDiskAccessMissing, plan: plan()))
        #expect(alert.title == "Full Disk Access is missing — Restorey can’t read your files")
        #expect(alert.identifier == "alert.agent.fullDiskAccessMissing")
        #expect(alert.threadIdentifier == "agent")
        #expect(try #require(content(.fullDiskAccessMissing, plan: plan())).identifier == alert.identifier)
        #expect(!alert.body.isEmpty)
    }

    @Test func checkInRejected() throws {
        let alert = try #require(AlertContent(
            condition: .checkInRejected, plan: plan(), history: PlanRunHistory(), now: now, checkInStatus: 404))
        #expect(alert.title == "Check-in URL rejected — Home")
        #expect(alert.body
            == "The monitoring service returned HTTP 404, so it won’t alert you if backups stop. Check the URL in this plan’s settings.")
        // After a restart the status isn't known.
        let unknown = try #require(content(.checkInRejected, plan: plan()))
        #expect(!unknown.body.contains("HTTP"))
    }

    @Test func loadError() {
        let alert = AlertContent.loadError("config.json can’t be read: bad JSON. The file has been left as it is.")
        #expect(alert.title == "Restorey has stopped — its settings can’t be read")
        #expect(alert.identifier == "alert.agent.loadError")
        #expect(alert.body == "config.json can’t be read: bad JSON. The file has been left as it is.")
    }

    @Test func noRecentSuccessCountsTheDays() throws {
        var history = PlanRunHistory()
        history.lastSuccessAt = now.addingTimeInterval(-3 * 86_400 - 60)
        let plan = plan(created: now.addingTimeInterval(-30 * 86_400))
        #expect(try #require(content(.noRecentSuccess, plan: plan, history: history)).title == "No backup in 3 days — Home")
        history.lastSuccessAt = now.addingTimeInterval(-5.5 * 86_400)
        #expect(try #require(content(.noRecentSuccess, plan: plan, history: history)).title == "No backup in 5 days — Home")
        // Never succeeded: counted from the plan's creation.
        let never = try #require(content(.noRecentSuccess, plan: plan, history: PlanRunHistory()))
        #expect(never.title == "No backup in 30 days — Home")
    }

    @Test func noRecentSuccessSaysOneDay() throws {
        var plan = plan(created: now.addingTimeInterval(-30 * 86_400))
        plan.noSuccessAlertDays = 1
        var history = PlanRunHistory()
        history.lastSuccessAt = now.addingTimeInterval(-86_400 - 60)
        #expect(try #require(content(.noRecentSuccess, plan: plan, history: history)).title == "No backup in 1 day — Home")
    }

    @Test func listingsGrowthNamesTheSizeAndWhereToLook() throws {
        let home = plan()
        var flagged = record(.backup, .success(snapshotID: "a"), planID: home.id)
        flagged.listingsStored = 1_100_000_000
        flagged.listingsGrowth = ListingsGrowth(bytes: 1_100_000_000, usual: 18_000_000)
        var history = PlanRunHistory()
        history.record(flagged)
        let alert = try #require(content(.listingsGrowth, plan: home, history: history))
        #expect(alert.title == "Unusually large backups — Home")
        #expect(alert.body
            == "This backup stored 1.1 GB of folder listings, about 61 times the usual 18 MB. History shows the backup.")
        #expect(alert.playsSound)
        #expect(alert.identifier == "alert.\(home.id.uuidString).listingsGrowth")
        #expect(alert.threadIdentifier == "plan.\(home.id.uuidString)")
        // Nothing to say when history holds no flagged backup.
        #expect(content(.listingsGrowth, plan: home) == nil)
    }

    @Test func notificationsOffIsNeverPosted() {
        #expect(content(.notificationsOff, plan: plan()) == nil)
    }

    /// One banner per plan and condition: a re-notification replaces the last one. One thread per plan.
    @Test func identifiers() throws {
        let home = plan()
        let other = plan()
        let a = try #require(content(.backupFailed, plan: home))
        let b = try #require(content(.checkFailed, plan: home))
        let c = try #require(content(.backupFailed, plan: other))
        #expect(a.identifier == "alert.\(home.id.uuidString).backupFailed")
        #expect(a.identifier == (try #require(content(.backupFailed, plan: home))).identifier)
        #expect(a.identifier != b.identifier)
        #expect(a.identifier != c.identifier)
        #expect(a.threadIdentifier == "plan.\(home.id.uuidString)")
        #expect(a.threadIdentifier == b.threadIdentifier)
        #expect(a.threadIdentifier != c.threadIdentifier)
    }

    // MARK: Backup started and finished

    /// 9:19 am on the test calendar's clock, which `DisplayFormat.time` writes "09:19" for en_AU, as the menu does.
    private let nineNineteen = Date(timeIntervalSince1970: 1_800_004_740)
    private let auLocale = Locale(identifier: "en_AU")
    private var cal: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }

    private func named(_ name: String) -> Plan {
        var plan = plan()
        plan.name = name
        return plan
    }

    private func backupRecord(_ outcome: RunOutcome, plan: Plan) -> RunRecord {
        RunRecord(
            id: UUID(), planID: plan.id, operation: .backup, trigger: .scheduled, startedAt: now,
            endedAt: nineNineteen, outcome: outcome, summary: nil, logFile: "")
    }

    @Test func startedAndFinishedShareOnePerPlanIdentifier() throws {
        let planA = named("Home")
        let planB = named("Photos")
        let started = AlertContent.backupStarted(plan: planA, at: nineNineteen, calendar: cal, locale: auLocale)
        let finished = try #require(AlertContent.backupFinished(
            plan: planA, record: backupRecord(.success(snapshotID: "abc"), plan: planA), calendar: cal, locale: auLocale))
        let other = AlertContent.backupStarted(plan: planB, at: nineNineteen, calendar: cal, locale: auLocale)
        #expect(started.identifier == finished.identifier)
        #expect(started.identifier == "event.\(planA.id.uuidString)")
        #expect(other.identifier != started.identifier)
        #expect(started.threadIdentifier == "plan.\(planA.id.uuidString)")
        #expect(finished.threadIdentifier == started.threadIdentifier)
        #expect(started.title == "Backing up — Home")
        #expect(finished.title == "Backed up — Home")
        #expect(started.body == "Started at 09:19")
        #expect(finished.body == "Finished at 09:19")
    }

    /// Problems chime; a backup starting or finishing is quiet.
    @Test func onlyProblemsPlayASound() throws {
        let plan = plan()
        let started = AlertContent.backupStarted(plan: plan, at: nineNineteen, calendar: cal, locale: auLocale)
        let finished = try #require(AlertContent.backupFinished(
            plan: plan, record: backupRecord(.unchanged, plan: plan), calendar: cal, locale: auLocale))
        #expect(!started.playsSound)
        #expect(!finished.playsSound)
        #expect(try #require(content(.backupFailed, plan: plan)).playsSound)
        #expect(try #require(content(.fullDiskAccessMissing, plan: plan)).playsSound)
        #expect(AlertContent.loadError("x").playsSound)
    }

    /// The same thread as the plan's problem alerts, but never their identifier, so neither replaces the other.
    @Test func eventsSitBesideTheProblemAlerts() throws {
        let plan = plan()
        let started = AlertContent.backupStarted(plan: plan, at: nineNineteen, calendar: cal, locale: auLocale)
        let failed = try #require(content(.backupFailed, plan: plan))
        #expect(started.threadIdentifier == failed.threadIdentifier)
        #expect(started.identifier != failed.identifier)
    }

    @Test func finishedIsOnlyForABackupThatSavedItsData() {
        let plan = plan()
        func finished(_ outcome: RunOutcome) -> AlertContent? {
            AlertContent.backupFinished(plan: plan, record: backupRecord(outcome, plan: plan), calendar: cal, locale: auLocale)
        }
        #expect(finished(.cancelled) == nil)
        #expect(finished(.paused) == nil)
        #expect(finished(.stoppedBySystem) == nil)
        #expect(finished(.skipped(.onBattery)) == nil)
        #expect(finished(.locked) == nil)
        #expect(finished(.failed(exitCode: 1, reason: "x")) == nil)
        #expect(finished(.interrupted) == nil)
        #expect(finished(.wrongPassword) == nil)
        #expect(finished(.success(snapshotID: nil)) == nil, "a backup always makes a snapshot or is unchanged")
        #expect(finished(.warning(unreadable: 1))?.body == "1 file couldn’t be read")
        #expect(finished(.warning(unreadable: 3))?.body == "3 files couldn’t be read")

        // Much smaller than the last complete backup (`BackupShrink`): never "Backed up".
        var shrunk = backupRecord(.warning(unreadable: 1), plan: plan)
        shrunk.shrink = BackupShrink(files: 1, previousFiles: 501, bytes: 1, previousBytes: 2)
        let incomplete = AlertContent.backupFinished(plan: plan, record: shrunk, calendar: cal, locale: auLocale)
        #expect(incomplete?.title == "Backup incomplete — \(plan.name)")
        #expect(incomplete?.body
            == "Much smaller than the last complete backup: 1 file, down from 501. A folder may be missing or unreadable")
        #expect(finished(.unchanged)?.body == "Nothing new to back up")
        #expect(finished(.unchanged)?.title == "Backed up — Home")
    }
}
