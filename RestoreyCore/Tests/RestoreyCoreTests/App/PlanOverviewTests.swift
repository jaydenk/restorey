import Foundation
import Testing
@testable import RestoreyCore

/// A plan's Overview tab in Settings (Task 14c, owner 15 Nov 2026; layout ruling R1): a headline with the plan's state
/// only ("Up to date", "Backing up — 42%", "Backup failed", …) and the menu's reason where there is one, then the times,
/// only in the Last backup and Next backup rows ("Today at 17:10"), and the menu's actions, enabled as its items are.
/// Brisbane time, en-AU.
struct PlanOverviewTests {
    private static let locale = Locale(identifier: "en_AU")
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Australia/Brisbane")!
        calendar.locale = locale
        return calendar
    }()

    private static func at(_ hour: Int, _ minute: Int, day: Int = 15) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute))!
    }

    private static let now = at(14, 20)

    private static func plan(setup: Bool = true, kit: Bool = true, checkIn: Bool = true) -> Plan {
        var plan = Plan.newHotPlan(
            name: "Local · repo", repository: .raw(repository: "/Users/me/restorey-test/repo", environmentNames: []),
            origin: .created, hostLabel: "mac", sources: ["/Users/me"], exclusions: [], now: now)
        plan.hasCheckInURL = checkIn
        plan.setupCompletedAt = setup ? now : nil
        plan.recoveryKitConfirmedAt = kit && setup ? now : nil
        plan.noSuccessAlertDays = 3
        return plan
    }

    private static func record(_ plan: Plan, _ outcome: RunOutcome, at end: Date) -> RunRecord {
        RunRecord(
            id: UUID(), planID: plan.id, operation: .backup, trigger: .scheduled,
            startedAt: end.addingTimeInterval(-60), endedAt: end, outcome: outcome, summary: nil, logFile: "")
    }

    private static func status(
        _ plan: Plan = plan(), phase: PlanPhase = .idle, backup: RunOutcome? = .success(snapshotID: "a"),
        backedUpAt: Date = at(14, 16), failed: RunOutcome? = nil, failedAt: Date = at(14, 18), next: Date? = at(15, 16),
        alerts: [AlertCondition] = [], verdictKnown: Bool = true
    ) -> PlanStatus {
        let good = backup.map { record(plan, $0, at: backedUpAt) }
        let bad = failed.map { record(plan, $0, at: failedAt) }
        let verdict = verdictKnown ? bad ?? good : nil
        return PlanStatus(
            plan: plan, phase: phase, lastRecord: bad ?? good, nextRunAt: next, alerts: alerts, lastBackup: good,
            latestBackupRecord: verdict, latestBackupVerdict: verdict)
    }

    private static func overview(_ plan: PlanStatus, health: AgentHealthState = .healthy) -> PlanOverview {
        MenuPresentation.overview(
            planID: plan.plan.id, health: health,
            status: AgentStatus(plans: [plan], configError: nil, fdaMissing: false, generatedAt: now),
            notificationsAuthorised: true, now: now, calendar: calendar, locale: locale)!
    }

    private static func menuLine(_ plan: PlanStatus) -> PlanLine {
        MenuPresentation.planLine(for: plan, now: now, calendar: calendar, locale: locale)
    }

    private static func enabled(_ overview: PlanOverview) -> [PlanOverview.Button.Kind: Bool] {
        Dictionary(uniqueKeysWithValues: overview.buttons.map { ($0.kind, $0.enabled) })
    }

    /// No time of day in the headline or its reason: times are the rows' alone (ruling R1).
    private static func expectNoTimeOfDay(_ overview: PlanOverview, sourceLocation: SourceLocation = #_sourceLocation) {
        let text = ([overview.headline] + [overview.reason].compactMap { $0 }).joined(separator: " ")
        #expect(text.range(of: #"\d{1,2}:\d{2}"#, options: .regularExpression) == nil, sourceLocation: sourceLocation)
    }

    // MARK: Each state

    @Test func anIdlePlanIsUpToDateWithItsTimesInTheRows() {
        let overview = Self.overview(Self.status())
        #expect(overview.headline == "Up to date")
        #expect(overview.reason == nil)
        #expect(overview.severity == nil)
        #expect(overview.lastBackup == .init(value: "Today at 14:16", detail: nil))
        #expect(overview.nextBackup == .init(value: "Today at 15:16", detail: nil))
        #expect(Self.enabled(overview) == [.backUpNow: true, .restoreFiles: true])
        Self.expectNoTimeOfDay(overview)
    }

    /// Review R1 (b): the plan's off-Mac banner (no check-in URL) colours the menu's banner, never the plan's
    /// headline, which has nothing that needs attention.
    @Test func aPlanBannerDoesntColourTheHeadline() {
        let overview = Self.overview(Self.status(Self.plan(checkIn: false)))
        #expect(overview.headline == "Up to date")
        #expect(overview.severity == nil)
    }

    @Test func aRunningBackupShowsItsProgressAndCanBePaused() {
        let progress = BackupStatus(percentDone: 0.42, totalBytes: 1_000_000_000, bytesDone: 420_000_000, scanFinished: true)
        let plan = Self.status(phase: .running(progress, retrying: nil))
        let overview = Self.overview(plan)
        #expect(overview.headline == "Backing up — 42%")
        #expect(overview.reason == Self.menuLine(plan).detail)
        #expect(overview.progress == 0.42)
        #expect(overview.nextBackup == nil)
        #expect(Self.enabled(overview) == [.backUpNow: false, .pause: true, .cancel: true, .restoreFiles: true])
    }

    /// Design of 22 Dec 2026: the repository's size is here, with its age, not in the menu.
    @Test func theRepositorysSizeHasARowOnceMeasured() {
        var plan = Self.status()
        #expect(Self.overview(plan).repositorySize == nil, "not measured: no row")
        plan.repositorySize = RepositorySize(bytes: 257_000_000_000, measuredAt: Self.at(14, 20, day: 1))
        let row = PlanOverview.Row(value: "257 GB, measured 2 weeks ago", detail: nil)
        #expect(Self.overview(plan).repositorySize == row)
        // It is a fact about the repository, whatever the plan is doing.
        for phase in [PlanPhase.running(nil, retrying: nil), .paused(until: Self.at(15, 0)), .stopped(reason: "x")] {
            plan.phase = phase
            #expect(Self.overview(plan).repositorySize == row, "\(phase)")
        }
    }

    @Test func aBackupStillBeingCountedHasNoPercentageOrFraction() {
        let progress = BackupStatus(percentDone: 1, totalFiles: 52_000, filesDone: 52_000, totalBytes: 9, bytesDone: 9)
        let overview = Self.overview(Self.status(phase: .running(progress, retrying: nil)))
        #expect(overview.headline == "Backing up")
        #expect(overview.reason == "Checking for changes… 52,000 files so far")
        #expect(overview.progress == nil)
        #expect(overview.isChecking)
        #expect(overview.severity == nil)
    }

    @Test func aBackupWithNoProgressYetIsJustBackingUp() {
        #expect(Self.overview(Self.status(phase: .running(nil, retrying: nil))).headline == "Backing up")
    }

    @Test func aFailedBackupSaysWhyAndTheRowSaysWhen() {
        let plan = Self.status(failed: .wrongPassword, alerts: [.backupFailed])
        let overview = Self.overview(plan)
        #expect(overview.headline == "Backup failed")
        #expect(overview.reason == "wrong password")
        #expect(overview.reason == Self.menuLine(plan).detail)
        #expect(overview.severity == .error)
        #expect(overview.lastBackup == .init(value: "Today at 14:18", detail: "Failed"))
        Self.expectNoTimeOfDay(overview)
    }

    /// Review minor 3: the Last backup row follows an active `backupFailed` alert, as the headline does, even when the
    /// failed run has aged out of the records the status carries.
    @Test func anActiveFailureAlertWinsOverAnOlderSuccess() {
        let plan = Self.status(alerts: [.backupFailed], verdictKnown: false)
        let overview = Self.overview(plan)
        #expect(overview.headline == "Backup failed")
        #expect(overview.lastBackup == .init(value: "Not known", detail: "Failed"))
    }

    @Test func aPausedPlanSaysWhenItResumes() {
        let plan = Self.status(phase: .paused(until: Self.at(16, 0)))
        let overview = Self.overview(plan)
        #expect(overview.headline == "Paused")
        #expect(overview.isPaused)
        #expect(overview.reason == nil)
        #expect(overview.nextBackup == .init(value: "Today at 16:00", detail: "When the pause ends"))
        #expect(Self.enabled(overview) == [.backUpNow: true, .resume: true, .restoreFiles: true])
        Self.expectNoTimeOfDay(overview)
    }

    @Test func aStoppedPlanSaysWhy() {
        let overview = Self.overview(Self.status(phase: .stopped(reason: "The repository password is wrong")))
        #expect(overview.headline == "Stopped")
        #expect(overview.reason == "The repository password is wrong")
        #expect(overview.severity == .error)
        #expect(overview.nextBackup == nil)
        #expect(Self.enabled(overview) == [.backUpNow: true, .restoreFiles: true])
    }

    @Test func aPlanNeedingANewKitIsWaitingForIt() {
        let overview = Self.overview(Self.status(Self.plan(kit: false)))
        #expect(overview.headline == "Waiting for a new recovery kit")
        #expect(overview.severity == .warning)
        #expect(Self.enabled(overview) == [.backUpNow: false, .restoreFiles: true])
    }

    @Test func aPlanThatNeverRanSaysSo() {
        let overview = Self.overview(Self.status(backup: nil))
        #expect(overview.headline == "No backup yet")
        #expect(overview.lastBackup == .init(value: "None yet", detail: nil))
        #expect(overview.nextBackup == .init(value: "Today at 15:16", detail: nil))
    }

    @Test func aWarningNeedsAttentionWithTheMenusReason() {
        let plan = Self.status(backup: .warning(unreadable: 2))
        let overview = Self.overview(plan)
        #expect(overview.headline == "Needs attention")
        #expect(overview.reason == "2 files couldn’t be read")
        #expect(overview.severity == .warning)
        #expect(overview.lastBackup == .init(value: "Today at 14:16", detail: nil))
    }

    @Test func aSkippedRunNeedsAttentionWithItsReason() {
        let plan = Self.status(phase: .skipped(.volumeNotMounted("Photos")))
        let overview = Self.overview(plan)
        #expect(overview.headline == "Needs attention")
        #expect(overview.reason == "Skipped: Photos isn’t connected")
    }

    @Test func noRecentSuccessKeepsTheMenusWords() {
        let plan = Self.status(alerts: [.noRecentSuccess])
        let overview = Self.overview(plan)
        #expect(overview.headline == "No successful backup in 3 days")
        #expect(overview.headline == Self.menuLine(plan).status)
        #expect(overview.severity == .error)
    }

    @Test func rowsNameTheDay() {
        let plan = Self.status(backedUpAt: Self.at(9, 5, day: 14), next: Self.at(9, 0, day: 16))
        let overview = Self.overview(plan)
        #expect(overview.lastBackup?.value == "Yesterday at 09:05")
        #expect(overview.nextBackup?.value == "Tomorrow at 09:00")
        let older = Self.overview(Self.status(backedUpAt: Self.at(9, 5, day: 9), next: Self.at(9, 0, day: 18)))
        #expect(older.lastBackup?.value == "9 Nov at 09:05")
        #expect(older.nextBackup?.value == "18 Nov at 09:00")
    }

    /// Re-review N1: a plan with no backup yet whose first run was skipped says why, not just "Needs attention".
    @Test func aSkippedFirstRunSaysWhy() {
        let overview = Self.overview(Self.status(phase: .skipped(.onBattery), backup: nil))
        #expect(overview.headline == "Needs attention")
        #expect(overview.reason == SkipReason.onBattery.summary)
        #expect(overview.nextBackup == .init(value: "Today at 15:16", detail: nil))
    }

    /// The folder-listings alert reaches the headline the way the check-in alert does: "Needs attention", with the
    /// menu's sentence as the reason, in amber (final review I1).
    @Test func unusuallyLargeBackupsNeedAttention() {
        let flagged = Self.overview(Self.status(alerts: [.listingsGrowth]))
        #expect(flagged.headline == "Needs attention")
        #expect(flagged.reason == "Unusually large backups: see History")
        #expect(flagged.severity == .warning)
        let plain = Self.overview(Self.status())
        #expect(plain.headline == "Up to date")
        #expect(plain.reason == nil)
        #expect(plain.severity == nil)
    }

    /// Ruling R1 (b), exhaustively (re-review N1): over every phase, every combination of the alerts that colour a
    /// plan, a backup absent, good or with a warning, a failed run known or not, and every kit state, a coloured
    /// headline always comes with its reason or is the reason itself. Also with the agent unable to answer.
    @Test func aColouredHeadlineAlwaysSaysWhy() {
        let progress = BackupStatus(percentDone: 0.5, totalBytes: 100, bytesDone: 50)
        let phases: [PlanPhase] = [
            .idle, .running(nil, retrying: nil), .running(progress, retrying: "Can’t reach it"),
            .paused(until: Self.at(16, 0)), .stopped(reason: "The repository password is wrong"),
            .skipped(.onBattery), .skipped(.agentUpdating), .skipped(.volumeNotMounted("Photos")),
        ]
        let colouring: [AlertCondition] = [
            .backupFailed, .noRecentSuccess, .checkInRejected, .checkFailed, .configurationError, .listingsGrowth,
        ]
        let alertSets = (0..<(1 << colouring.count)).map { mask in
            colouring.enumerated().filter { mask & (1 << $0.offset) != 0 }.map(\.element)
        }
        let backups: [RunOutcome?] = [nil, .success(snapshotID: "a"), .warning(unreadable: 3)]
        let failures: [RunOutcome?] = [nil, .wrongPassword]
        let kits = [true, false]
        let healths: [AgentHealthState] = [.healthy, .notRunning(reachable: true), .switchedOff]
        let selfExplaining: Set<String> = [
            "Backup failed", "Stopped", "Waiting for a new recovery kit", "No successful backup in 3 days",
            "Backups aren’t running", "Backups are switched off",
        ]
        var checked = 0
        for phase in phases {
            for alerts in alertSets {
                for backup in backups {
                    for failure in failures {
                        for kit in kits {
                            for health in healths {
                                let state = Self.status(
                                    Self.plan(kit: kit), phase: phase, backup: backup, failed: failure, alerts: alerts)
                                let overview = Self.overview(state, health: health)
                                checked += 1
                                guard overview.severity != nil else { continue }
                                #expect(
                                    overview.reason != nil || selfExplaining.contains(overview.headline),
                                    "\(overview.headline) for \(phase), \(alerts), backup \(String(describing: backup)), kit \(kit), \(health)")
                                #expect(overview.headline.isEmpty == false)
                            }
                        }
                    }
                }
            }
        }
        #expect(checked == phases.count * alertSets.count * backups.count * failures.count * kits.count * healths.count)
    }

    // MARK: The agent not answering, and the buttons

    @Test func anAgentThatIsntRunningDisablesEverything() {
        let overview = Self.overview(Self.status(), health: .notRunning(reachable: true))
        #expect(overview.headline == "Backups aren’t running")
        #expect(overview.reason == "No backups will happen.")
        #expect(Self.enabled(overview) == [.backUpNow: false, .restoreFiles: false])
    }

    /// Review minor 5: Pause and Resume follow the menu's enablement, not just the phase.
    @Test func pauseAndResumeAreDisabledWhenTheAgentCantBeAsked() {
        let running = Self.status(phase: .running(nil, retrying: nil))
        #expect(Self.enabled(Self.overview(running, health: .notRunning(reachable: true)))[.pause] == false)
        let paused = Self.status(phase: .paused(until: Self.at(16, 0)))
        #expect(Self.enabled(Self.overview(paused, health: .notRunning(reachable: true)))[.resume] == false)
    }

    @Test func aPausedPlanNeedingANewKitCantBeResumedHere() {
        let paused = Self.status(Self.plan(kit: false), phase: .paused(until: Self.at(16, 0)))
        #expect(Self.enabled(Self.overview(paused))[.resume] == false)
    }

    @Test func aPlanTheStatusDoesntListHasNoOverview() {
        let overview = MenuPresentation.overview(
            planID: UUID(), health: .healthy,
            status: AgentStatus(plans: [Self.status()], configError: nil, fdaMissing: false, generatedAt: Self.now),
            notificationsAuthorised: true, now: Self.now, calendar: Self.calendar, locale: Self.locale)
        #expect(overview == nil)
    }

    /// The brief's order (Back Up Now first); the menu lists Resume first.
    @Test func theButtonsAreInTheBriefsOrderWithTheMenusTitles() {
        let paused = Self.overview(Self.status(phase: .paused(until: Self.at(16, 0))))
        #expect(paused.buttons.map(\.kind) == [.backUpNow, .resume, .restoreFiles])
        #expect(paused.buttons.map(\.title) == ["Back Up Now", "Resume", "Restore Files…"])
    }

    /// While a backup runs, Cancel Backup sits beside Pause (which opens the lengths); idle and paused plans have none.
    @Test func cancelBackupSitsBesidePauseWhileRunning() {
        let running = Self.overview(Self.status(phase: .running(nil, retrying: nil)))
        #expect(running.buttons.map(\.kind) == [.backUpNow, .pause, .cancel, .restoreFiles])
        #expect(running.buttons.map(\.title) == ["Back Up Now", "Pause", "Cancel Backup", "Restore Files…"])
        #expect(!Self.overview(Self.status()).buttons.map(\.kind).contains(.cancel))
        let paused = Self.overview(Self.status(phase: .paused(until: Self.at(16, 0))))
        #expect(!paused.buttons.map(\.kind).contains(.cancel))
        let unreachable = Self.overview(
            Self.status(phase: .running(nil, retrying: nil)), health: .notRunning(reachable: true))
        #expect(Self.enabled(unreachable)[.cancel] == false)
    }

    /// v0.1.2: a tidy held back by a jump in unreadable files is said under the last backup, as information only.
    @Test func theOverviewSaysWhenTheTidyWasHeldBack() {
        var plan = Self.status()
        #expect(Self.overview(plan).tidyHeldBackNote == nil)
        let quiet = Self.overview(plan)
        plan.tidyHeldBack = "Old snapshots weren’t removed: 412 files couldn’t be read, up from 3 last time."
        let shown = Self.overview(plan)
        #expect(shown.tidyHeldBackNote == "Old snapshots weren’t removed: 412 files couldn’t be read, up from 3 last time.")
        #expect(shown.headline == quiet.headline)
        #expect(shown.severity == quiet.severity)
        #expect(shown.reason == quiet.reason)
    }

    /// The other messages the agent records (`PlanRunner+EarlierSnapshots`) read as one sentence too, whatever their lead.
    @Test(arguments: [
        ("Restorey couldn’t remove the earlier snapshots: Another restic holds the repository’s lock.",
         "Another restic holds the repository’s lock"),
        ("Restorey can’t remove those snapshots: the plan was changed.", "the plan was changed"),
        ("Another restic holds the repository’s lock", "Another restic holds the repository’s lock"),
    ])
    func theRemovalNoteDropsTheAgentsOwnLead(problem: String, reason: String) {
        var plan = Self.status()
        plan.earlierRemovalProblem = problem
        #expect(Self.overview(plan).earlierRemovalNote
            == "Couldn’t remove the earlier snapshots you chose: \(reason); Restorey will try again after the next backup.")
    }

    @Test func aRemovalProblemWithNoReasonAfterItsLeadIsSaidAsItIs() {
        var plan = Self.status()
        plan.earlierRemovalProblem = "Restorey couldn’t read restic’s list of snapshots to remove"
        #expect(Self.overview(plan).earlierRemovalNote
            == "Couldn’t read restic’s list of snapshots to remove; Restorey will try again after the next backup.")
    }

    /// A stopped plan's Overview says it is stopped, and why, even when no backup has succeeded for days.
    @Test func aStoppedPlanThatAlsoHasNoRecentSuccessShowsItsStopReason() {
        let plan = Self.status(phase: .stopped(reason: "Wrong password"), alerts: [.noRecentSuccess])
        let shown = Self.overview(plan)
        #expect(shown.headline == "Stopped")
        #expect(shown.reason == "Wrong password")
    }

    /// Final review I2: the Overview says a lasting failure to remove the chosen earlier snapshots, as information only.
    @Test func theOverviewSaysWhenTheChosenRemovalKeepsFailing() {
        var plan = Self.status()
        #expect(Self.overview(plan).earlierRemovalNote == nil)
        let quiet = Self.overview(plan)
        plan.earlierRemovalProblem = "Restorey couldn’t count the earlier snapshots: Fatal: the preview broke."
        let shown = Self.overview(plan)
        // One sentence: the agent's own "Restorey couldn’t count the earlier snapshots:" lead is not said twice.
        #expect(shown.earlierRemovalNote == "Couldn’t remove the earlier snapshots you chose: Fatal: the preview broke; Restorey will try again after the next backup.")
        // Information only: the headline, its colour and the reason are as without it.
        #expect(shown.headline == quiet.headline)
        #expect(shown.severity == quiet.severity)
        #expect(shown.reason == quiet.reason)
        #expect(MenuPresentation.make(
            health: .healthy,
            status: AgentStatus(plans: [plan], configError: nil, fdaMissing: false, generatedAt: Self.now),
            notificationsAuthorised: true, now: Self.now, calendar: Self.calendar, locale: Self.locale).icon == .ok)
    }

    // MARK: Task 16b: the files that couldn't be read

    @Test func aWarningBackupsItemsAreOnTheOverview() {
        let items = [UnreadableItem(path: "/Users/me/a", reason: "operation not permitted")]
        let plan = Self.plan()
        var withItems = Self.status(plan, backup: .warning(unreadable: 2))
        var record = withItems.lastBackup!
        record.unreadableItems = items
        withItems.lastBackup = record
        let overview = Self.overview(withItems)
        #expect(overview.unreadable == UnreadableSummary(count: 2, items: items))
        // The line itself is the menu's, unchanged.
        #expect(overview.reason?.contains("2 files couldn’t be read") == true)
        #expect(overview.severity == .warning)
        // Nothing kept (an older record): the line stays text.
        #expect(Self.overview(Self.status(plan, backup: .warning(unreadable: 2))).unreadable == nil)
        #expect(Self.overview(Self.status(plan)).unreadable == nil)
    }

    /// The button sits under the "couldn't be read" line, so it shows only where the line does.
    @Test func theItemsAreOnlyOnTheOverviewWhenTheLineIsShown() {
        let items = [UnreadableItem(path: "/Users/me/a", reason: "operation not permitted")]
        func warning(phase: PlanPhase = .idle, alerts: [AlertCondition] = [], plan: Plan = Self.plan()) -> PlanStatus {
            var status = Self.status(plan, phase: phase, backup: .warning(unreadable: 2), alerts: alerts)
            var record = status.lastBackup!
            record.unreadableItems = items
            status.lastBackup = record
            return status
        }
        #expect(Self.overview(warning()).unreadable?.items == items)
        #expect(Self.overview(warning(alerts: [.backupFailed])).unreadable == nil)
        #expect(Self.overview(warning(alerts: [.noRecentSuccess])).unreadable == nil)
        #expect(Self.overview(warning(phase: .paused(until: Self.at(16, 0)))).unreadable == nil)
        #expect(Self.overview(warning(phase: .stopped(reason: "x"))).unreadable == nil)
        #expect(Self.overview(warning(phase: .running(nil, retrying: nil))).unreadable == nil)
        #expect(Self.overview(warning(plan: Self.plan(kit: false))).unreadable == nil)
    }

    // MARK: Task 16d: the biggest additions

    private static let additions = BiggestAdditions(
        files: [.init(path: "/Users/me/Pictures/P.photoslibrary/database/Photos.sqlite", bytesAdded: 150_000_000)],
        folders: [.init(path: "/Users/me/Pictures/P.photoslibrary", bytesAdded: 150_000_000)], totalBytesAdded: 150_000_000)

    private static func withAdditions(
        packed: Int, _ backup: RunOutcome = .success(snapshotID: "a"), alerts: [AlertCondition] = []
    ) -> PlanStatus {
        var status = Self.status(Self.plan(), backup: backup, alerts: alerts)
        var record = status.lastBackup!
        record.summary = BackupSummary(dataAddedPacked: packed, snapshotID: "a")
        record.biggestAdditions = Self.additions
        status.lastBackup = record
        return status
    }

    @Test func theLastBackupsBiggestAdditionsShowWhenItAddedMoreThan100MB() {
        let shown = Self.overview(Self.withAdditions(packed: 100_000_001))
        #expect(shown.biggestAdditions == BiggestAdditionsSummary(
            line: "Biggest additions: Photos.sqlite 150 MB", additions: Self.additions))
        // Information only: the headline, its colour and the reason are as without it.
        let quiet = Self.overview(Self.withAdditions(packed: 100_000_000))
        #expect(quiet.biggestAdditions == nil)
        #expect(shown.headline == quiet.headline)
        #expect(shown.severity == quiet.severity)
        #expect(shown.reason == quiet.reason)
        // A warning backup too; none while the row shows a failure, and none without a record of them.
        #expect(Self.overview(Self.withAdditions(packed: 200_000_000, .warning(unreadable: 1))).biggestAdditions != nil)
        #expect(Self.overview(Self.withAdditions(packed: 200_000_000, alerts: [.backupFailed])).biggestAdditions == nil)
        #expect(Self.overview(Self.status()).biggestAdditions == nil)
    }

    /// Task 16f: the Overview keeps to the files; the folder listings are in History's line and the sheet.
    @Test func theOverviewsLineNamesOnlyTheFiles() {
        var status = Self.withAdditions(packed: 200_000_000)
        status.lastBackup?.biggestAdditions?.listingsBytesAdded = 90_000_000
        #expect(Self.overview(status).biggestAdditions?.line == "Biggest additions: Photos.sqlite 150 MB")
        // Listings alone: the Overview names nothing.
        status.lastBackup?.biggestAdditions = BiggestAdditions(
            files: [], folders: [], totalBytesAdded: 0, listingsBytesAdded: 150_000_000)
        #expect(Self.overview(status).biggestAdditions == nil)
    }
}
