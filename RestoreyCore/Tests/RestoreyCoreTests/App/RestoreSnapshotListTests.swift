import Foundation
import Testing
@testable import RestoreyCore

/// The Restore Files window's list of backups: what it holds, which one is chosen first, and the words for each row.
struct RestoreSnapshotListTests {
    private static let locale = Locale(identifier: "en_AU")
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Australia/Brisbane")!
        calendar.locale = locale
        return calendar
    }()
    private static let planID = UUID()
    /// 23:21:59 UTC on 6 Dec 2026: 09:21 on 7 Dec in Brisbane.
    private static let morning = Date(timeIntervalSince1970: 1_796_599_319)

    private static func id(_ character: Character) -> String { String(repeating: character, count: 64) }

    private static func entry(
        _ character: Character, _ origin: SnapshotOrigin, minutesEarlier: Double = 0, paths: [String] = ["/Users/sam"]
    ) -> SnapshotEntry {
        SnapshotEntry(id: id(character), time: morning.addingTimeInterval(-minutesEarlier * 60), paths: paths, origin: origin)
    }

    private static func listed(_ entries: [SnapshotEntry]) -> RestoreSnapshotList {
        var list = RestoreSnapshotList(planID: planID)
        list.arrived(.list(SnapshotListReply(entries: entries)), for: planID)
        return list
    }

    private func rows(_ list: RestoreSnapshotList) -> [RestoreSnapshotList.Row] {
        list.rows(home: "/Users/sam", calendar: Self.calendar, locale: Self.locale)
    }

    private func chosen(_ list: RestoreSnapshotList) -> RestoreCommands.ChosenSnapshot? {
        list.chosen(calendar: Self.calendar, locale: Self.locale)
    }

    @Test func aNewListIsFetchingWithNothingChosen() {
        let list = RestoreSnapshotList(planID: Self.planID)
        #expect(list.state == .fetching)
        #expect(list.selectedID == nil)
        #expect(rows(list).isEmpty)
        #expect(chosen(list) == nil)
    }

    @Test func theNewestOfThisPlansIsSelected() {
        let list = Self.listed([
            Self.entry("a", .other), Self.entry("b", .thisPlan, minutesEarlier: 10), Self.entry("c", .thisPlan, minutesEarlier: 20),
        ])
        #expect(list.selectedID == Self.id("b"))
        #expect(chosen(list)?.id == Self.id("b"))
    }

    @Test func withNoneOfThisPlansTheNewestIsSelected() {
        let list = Self.listed([Self.entry("a", .other), Self.entry("b", .beforeThisPlan, minutesEarlier: 10)])
        #expect(list.selectedID == Self.id("a"))
    }

    /// The plan shown changed while the list was being fetched: the late answer is for another plan.
    @Test func aReplyForAnotherPlanIsIgnored() {
        var list = RestoreSnapshotList(planID: Self.planID)
        list.arrived(.list(SnapshotListReply(entries: [Self.entry("a", .thisPlan)])), for: UUID())
        list.arrived(.failed("Restorey’s background process isn’t answering."), for: UUID())
        #expect(list.state == .fetching)
        #expect(list.selectedID == nil)
    }

    @Test func anEmptyReplyAndAFailureAreUnavailableWithTheirSentences() {
        let empty = Self.listed([])
        #expect(empty.state == .unavailable("This repository has no backups from this Mac yet, so there’s nothing to choose."))
        #expect(empty.selectedID == nil)
        #expect(chosen(empty) == nil)

        var failed = RestoreSnapshotList(planID: Self.planID)
        failed.arrived(.failed("Restorey’s background process isn’t answering."), for: Self.planID)
        // The sentence that came says what went wrong (the agent's own begins "Restorey couldn’t list this plan’s
        // backups"), so only the consequence is added.
        #expect(failed.state == .unavailable(
            "Restorey’s background process isn’t answering. These commands restore the latest backup instead."))
        #expect(chosen(failed) == nil)
        #expect(rows(failed).isEmpty)
    }

    /// The development and the release build backed up in the same minute: two rows, told apart by who made them, and
    /// chosen by ID, never by the words.
    @Test func twoBackupsInTheSameMinuteAreTwoRowsSelectedByID() {
        var list = Self.listed([Self.entry("a", .other), Self.entry("b", .thisPlan, minutesEarlier: 0.5)])
        let rows = rows(list)
        #expect(rows.map(\.id) == [Self.id("a"), Self.id("b")])
        #expect(rows[0].when == rows[1].when)
        #expect(rows.map(\.madeBy) == ["another install or plan", "this plan"])
        #expect(list.selectedID == Self.id("b"))
        list.select(Self.id("a"))
        #expect(list.selectedID == Self.id("a"))
        #expect(chosen(list)?.id == Self.id("a"))
    }

    /// The list can be asked for twice for one plan (the plan was switched away and back while a backup held both
    /// requests up): the second answer must not undo a choice made after the first.
    @Test func aSecondAnswerKeepsAChoiceThatIsStillListed() {
        let entries = [Self.entry("a", .thisPlan), Self.entry("b", .thisPlan, minutesEarlier: 60)]
        var list = Self.listed(entries)
        list.select(Self.id("b"))
        list.arrived(.list(SnapshotListReply(entries: [Self.entry("c", .thisPlan, minutesEarlier: -5)] + entries)), for: Self.planID)
        #expect(list.selectedID == Self.id("b"))
        #expect(rows(list).count == 3)
    }

    /// A choice that the newer list no longer holds (tidied away since) can't stand: the first choice is made again.
    /// A failure after a list keeps the list and its choice (owner, 8 Dec 2026: the list from earlier stays usable).
    @Test func aSecondAnswerWithoutTheChosenBackupChoosesAgain() {
        var list = Self.listed([Self.entry("a", .thisPlan), Self.entry("b", .thisPlan, minutesEarlier: 60)])
        list.select(Self.id("b"))
        list.arrived(.list(SnapshotListReply(entries: [Self.entry("a", .thisPlan)])), for: Self.planID)
        #expect(list.selectedID == Self.id("a"))
        list.arrived(.failed("Restorey’s background process isn’t answering."), for: Self.planID)
        #expect(list.selectedID == Self.id("a"))
        #expect(list.refreshProblem != nil)
    }

    @Test func selectingAnUnknownIDChangesNothing() {
        var list = Self.listed([Self.entry("a", .thisPlan)])
        list.select(Self.id("f"))
        #expect(list.selectedID == Self.id("a"))
        var fetching = RestoreSnapshotList(planID: Self.planID)
        fetching.select(Self.id("a"))
        #expect(fetching.selectedID == nil)
    }

    @Test func aRowHasTheLocalDateTheFoldersAndWhoMadeIt() {
        let list = Self.listed([
            Self.entry("a", .thisPlan), Self.entry("b", .beforeThisPlan, minutesEarlier: 60, paths: ["/Users/sam", "/Volumes/Photos"]),
        ])
        #expect(rows(list) == [
            .init(id: Self.id("a"), when: "7 Dec 2026 at 09:21", folders: "Home", madeBy: "this plan"),
            .init(id: Self.id("b"), when: "7 Dec 2026 at 08:21", folders: "Home, Volumes/Photos", madeBy: "before this plan"),
        ])
    }

    @Test func foldersAreNamedShortly() {
        func folders(_ paths: [String]) -> String { RestoreSnapshotList.folders(paths, home: "/Users/sam") }
        #expect(folders(["/Users/sam"]) == "Home")
        #expect(folders(["/Users/sam/"]) == "Home")
        #expect(folders(["/Users/sam/Documents", "/Volumes/Photos"]) == "Documents, Volumes/Photos")
        #expect(folders(["/Users/sam/Library/Application Support"]) == "Application Support")
        #expect(folders(["/Users/samantha"]) == "Users/samantha", "not inside /Users/sam")
        #expect(folders(["/"]) == "/")
        #expect(folders([]) == "")
        #expect(RestoreSnapshotList.folders(["/Users/sam/Documents"], home: "/Users/sam/") == "Documents")
    }

    @Test func chosenCarriesTheRowsDate() {
        var list = Self.listed([Self.entry("a", .thisPlan), Self.entry("b", .thisPlan, minutesEarlier: 60)])
        list.select(Self.id("b"))
        #expect(chosen(list) == .init(id: Self.id("b"), when: "7 Dec 2026 at 08:21"))
        #expect(chosen(list)?.when == rows(list)[1].when)
    }

    @Test func theWordsWhileFetching() {
        // The list no longer waits for a backup (owner, 8 Dec 2026), so it says the same whatever is running.
        #expect(RestoreSnapshotList.fetchingText == "Listing this plan’s backups…")
    }

    // MARK: The list kept from last time (owner, 8 Dec 2026)

    @Test func aListKeptFromLastTimeShowsAtOnceAndIsMarkedAsBeingChecked() {
        let kept = SnapshotListReply(entries: [Self.entry("a", .thisPlan), Self.entry("b", .other, minutesEarlier: 5)])
        let list = RestoreSnapshotList(planID: Self.planID, kept: kept)
        #expect(list.state == .listed(kept.entries))
        #expect(list.selectedID == Self.id("a"))
        #expect(list.refreshing)
        #expect(list.refreshProblem == nil)
        // With nothing kept, or an empty list kept, it fetches as before.
        #expect(RestoreSnapshotList(planID: Self.planID, kept: nil).state == .fetching)
        #expect(!RestoreSnapshotList(planID: Self.planID, kept: nil).refreshing)
        #expect(RestoreSnapshotList(planID: Self.planID, kept: SnapshotListReply(entries: [])).state == .fetching)
    }

    @Test func theFreshListReplacesTheKeptOneAndKeepsTheChoice() {
        var list = RestoreSnapshotList(
            planID: Self.planID, kept: SnapshotListReply(entries: [Self.entry("a", .thisPlan), Self.entry("b", .other, minutesEarlier: 5)]))
        list.select(Self.id("b"))
        let fresh = [Self.entry("c", .thisPlan, minutesEarlier: -5), Self.entry("a", .thisPlan), Self.entry("b", .other, minutesEarlier: 5)]
        list.arrived(.list(SnapshotListReply(entries: fresh)), for: Self.planID)
        #expect(list.state == .listed(fresh))
        #expect(list.selectedID == Self.id("b"))
        #expect(!list.refreshing && list.refreshProblem == nil)
    }

    @Test func aRefreshThatFailsKeepsTheListAndSaysSo() {
        let kept = SnapshotListReply(entries: [Self.entry("a", .thisPlan)])
        var list = RestoreSnapshotList(planID: Self.planID, kept: kept)
        list.arrived(.failed("Restorey couldn’t reach its background process."), for: Self.planID)
        #expect(list.state == .listed(kept.entries))
        #expect(list.selectedID == Self.id("a"))
        #expect(!list.refreshing)
        #expect(list.refreshProblem
            == "This list is from earlier and couldn’t be checked: Restorey couldn’t reach its background process.")
        // A later answer clears it.
        list.arrived(.list(kept), for: Self.planID)
        #expect(list.refreshProblem == nil)
    }

    @Test func aFreshListThatIsEmptyReplacesTheKeptOne() {
        var list = RestoreSnapshotList(planID: Self.planID, kept: SnapshotListReply(entries: [Self.entry("a", .thisPlan)]))
        list.arrived(.list(SnapshotListReply(entries: [])), for: Self.planID)
        #expect(list.state == .unavailable(RestoreSnapshotList.emptyText))
        #expect(list.selectedID == nil)
    }
}
