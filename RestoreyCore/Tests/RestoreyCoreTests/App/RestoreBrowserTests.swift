import Foundation
import Testing
@testable import RestoreyCore

/// The Restore Files browser's state (design of 8 Dec 2026): the chosen backup's contents in columns, ticks, search,
/// what carries to another backup, and what a restore of the ticked items is asked for.
struct RestoreBrowserTests {
    private static let a = String(repeating: "aa", count: 32)
    private static let b = String(repeating: "bb", count: 32)
    private static let c = String(repeating: "cc", count: 32)
    private static let home = "/Users/k"
    private static let locale = Locale(identifier: "en_AU")
    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }
    /// 8 Dec 2026, midday UTC.
    private static let now = Date(timeIntervalSince1970: 1_796_731_200)
    /// 2 Dec 2026.
    private static let thisYear = Date(timeIntervalSince1970: 1_796_212_800)

    private static func entry(
        _ depth: UInt16, _ name: String, _ kind: IndexEntry.Kind = .folder, size: Int64 = 0,
        modified: Date = Date(timeIntervalSince1970: 0)
    ) -> IndexEntry {
        IndexEntry(depth: depth, kind: kind, size: size, modified: modified, name: name)
    }

    /// /Users/k/{Documents/{FabFilter/{a.ffp,b.ffp}, notes.txt, old.txt}, Music/sub/{x.mp3,y.mp3}, bad\nname}, /Volumes
    private static let treeA = BackupTree(entries: [
        entry(1, "Users"),
        entry(2, "k"),
        entry(3, "Documents"),
        entry(4, "FabFilter"),
        entry(5, "a.ffp", .file, size: 10),
        entry(5, "b.ffp", .file, size: 20),
        entry(4, "notes.txt", .file, size: 4, modified: thisYear),
        entry(4, "old.txt", .file, size: 2_400_000_000),
        entry(3, "Music"),
        entry(4, "sub"),
        entry(5, "x.mp3", .file, size: 100),
        entry(5, "y.mp3", .file, size: 100),
        entry(3, "bad\nname", .file, size: 1),
        entry(1, "Volumes"),
    ])

    /// A later backup without notes.txt or Music/sub.
    private static let treeB = BackupTree(entries: [
        entry(1, "Users"),
        entry(2, "k"),
        entry(3, "Documents"),
        entry(4, "FabFilter"),
        entry(5, "a.ffp", .file, size: 10),
        entry(5, "b.ffp", .file, size: 20),
        entry(4, "old.txt", .file, size: 5),
        entry(3, "Music"),
    ])

    private var format: RestoreBrowser.RowFormat {
        RestoreBrowser.RowFormat(calendar: Self.calendar, locale: Self.locale, now: Self.now)
    }

    private func ready(_ tree: BackupTree = RestoreBrowserTests.treeA, id: String = RestoreBrowserTests.a) -> RestoreBrowser {
        var browser = RestoreBrowser(home: Self.home, locale: Self.locale)
        browser.backupChanged(to: id)
        browser.arrived(tree, for: id)
        return browser
    }

    private func node(_ path: String, _ browser: RestoreBrowser) throws -> BackupTree.Node {
        let tree = try #require(browser.tree)
        return try #require(tree.node(atPath: path), "\(path)")
    }

    private func columnPaths(_ browser: RestoreBrowser) -> [String] {
        guard let tree = browser.tree else { return [] }
        return browser.columns.map(tree.path(of:))
    }

    private func names(_ browser: RestoreBrowser, column: Int) -> [String] {
        browser.rows(in: column, format: format).map(\.name)
    }

    private func row(_ path: String, _ browser: RestoreBrowser) throws -> RestoreBrowser.Row {
        browser.row(try node(path, browser), format: format)
    }

    // MARK: Columns

    @Test func itOpensAtTheHomeFolderWithTheFoldersAboveIt() {
        let browser = ready()
        #expect(columnPaths(browser) == ["/", "/Users", "/Users/k"])
        #expect(names(browser, column: 0) == ["Users", "Volumes"])
        #expect(names(browser, column: 1) == ["k"])
        // A name holding a control character shows it as a visible symbol, never a line break.
        #expect(names(browser, column: 2) == ["Documents", "Music", "bad␊name"])
        // The way down is marked open in each column.
        #expect(browser.rows(in: 0, format: format).map(\.isOpen) == [true, false])
        #expect(browser.rows(in: 2, format: format).map(\.isOpen) == [false, false, false])
    }

    @Test func aBackupWithoutTheHomeFolderOpensAtItsTop() {
        let browser = ready(BackupTree(entries: [Self.entry(1, "Volumes"), Self.entry(2, "Photos")]))
        #expect(columnPaths(browser) == ["/"])
        #expect(names(browser, column: 0) == ["Volumes"])
    }

    @Test func openingAFolderReplacesTheColumnsAfterIt() throws {
        var browser = ready()
        browser.open(try node("/Users/k/Documents", browser))
        browser.open(try node("/Users/k/Documents/FabFilter", browser))
        #expect(columnPaths(browser) == ["/", "/Users", "/Users/k", "/Users/k/Documents", "/Users/k/Documents/FabFilter"])
        #expect(names(browser, column: 4) == ["a.ffp", "b.ffp"])
        browser.open(try node("/Users/k/Music", browser))
        #expect(columnPaths(browser) == ["/", "/Users", "/Users/k", "/Users/k/Music"])
        browser.open(try node("/Users", browser))
        #expect(columnPaths(browser) == ["/", "/Users"])
    }

    @Test func choosingAFileShowsItsFolderWithTheFileMarked() throws {
        var browser = ready()
        let notes = try node("/Users/k/Documents/notes.txt", browser)
        browser.open(notes)
        #expect(columnPaths(browser) == ["/", "/Users", "/Users/k", "/Users/k/Documents"])
        #expect(browser.chosenFile == notes)
        #expect(try row("/Users/k/Documents/notes.txt", browser).isOpen)
        // Opening a folder afterwards forgets the file.
        browser.open(try node("/Users/k/Music", browser))
        #expect(browser.chosenFile == nil)
    }

    @Test func nothingIsShownOrDoneBeforeTheContentsArrive() {
        var browser = RestoreBrowser(home: Self.home, locale: Self.locale)
        browser.backupChanged(to: Self.a)
        #expect(browser.columns.isEmpty)
        #expect(browser.tree == nil)
        browser.open(0)
        browser.toggle(0)
        #expect(browser.columns.isEmpty)
        #expect(browser.ticks.isEmpty)
    }

    // MARK: Rows

    @Test func aFileRowHasItsSizeAndDateAndAFolderRowHasNeither() throws {
        let browser = ready()
        let notes = try row("/Users/k/Documents/notes.txt", browser)
        #expect(notes.kind == .file)
        #expect(notes.size == "4 B")
        // This year's date without the year; an older one with it.
        #expect(notes.modified == "2 Dec")
        #expect(try row("/Users/k/Documents/old.txt", browser).modified == "1 Jan 1970")
        #expect(try row("/Users/k/Documents/old.txt", browser).size == "2.4 GB")
        let documents = try row("/Users/k/Documents", browser)
        #expect(documents.kind == .folder)
        #expect(documents.size == nil)
        #expect(documents.modified == nil)
    }

    @Test func eachRowSaysWhatItIsForVoiceOver() throws {
        var browser = ready()
        browser.toggle(try node("/Users/k/Documents/notes.txt", browser))
        #expect(try row("/Users/k/Documents/notes.txt", browser).accessibilityLabel == "notes.txt, file, 4 B, ticked")
        #expect(try row("/Users/k/Documents/old.txt", browser).accessibilityLabel == "old.txt, file, 2.4 GB, not ticked")
        #expect(try row("/Users/k/Documents", browser).accessibilityLabel == "Documents, folder, partly ticked")
    }

    @Test func aNameThatCantBeTickedHasNoBoxAndSaysWhy() throws {
        var browser = ready()
        let bad = try node("/Users/k/bad\nname", browser)
        let row = browser.row(bad, format: format)
        #expect(!row.canTick)
        #expect(row.cantTickReason
            == "This name holds a character restic’s command line can’t carry safely. Tick the folder it’s in to restore it.")
        #expect(row.accessibilityLabel == "bad␊name, file, 1 B, can’t be ticked by itself")
        browser.toggle(bad)
        #expect(browser.ticks.isEmpty)
        #expect(try self.row("/Users/k/Documents", browser).cantTickReason == nil)
    }

    /// /Users/k/{bad\nfolder/{x.txt, odd\tname}, fine.txt}, /Volumes
    private static let badFolderTree = BackupTree(entries: [
        entry(1, "Users"),
        entry(2, "k"),
        entry(3, "bad\nfolder"),
        entry(4, "x.txt", .file, size: 1),
        entry(4, "odd\tname", .file, size: 1),
        entry(3, "fine.txt", .file, size: 4),
        entry(1, "Volumes"),
    ])

    /// A clean name inside a folder restic's command line can't carry has no box, and says it is the folder above that
    /// is the trouble and how to restore it anyway (final review I1).
    @Test func anEntryInsideAFolderThatCantBeTickedHasNoBoxAndSaysWhy() throws {
        var browser = ready(Self.badFolderTree)
        let x = try node("/Users/k/bad\nfolder/x.txt", browser)
        let row = browser.row(x, format: format)
        #expect(!row.canTick)
        #expect(row.cantTickReason == RestoreBrowser.folderAboveCantTickReason)
        #expect(row.cantTickReason
            == "A folder above this one has a name holding a character restic’s command line can’t carry safely. Tick a folder above that one to restore it.")
        #expect(row.accessibilityLabel == "x.txt, file, 1 B, can’t be ticked by itself")
        // A bad name inside the bad folder: its own folder can't be ticked either, so the same advice.
        #expect(try self.row("/Users/k/bad\nfolder/odd\tname", browser).cantTickReason == RestoreBrowser.folderAboveCantTickReason)
        // The badly named folder itself: tick the folder it's in.
        #expect(try self.row("/Users/k/bad\nfolder", browser).cantTickReason == RestoreBrowser.cantTickReason)

        // Ticking it does nothing, so Restore never meets a path it can't carry and blames the number of items.
        browser.toggle(x)
        #expect(browser.ticks.isEmpty)
        #expect(browser.selection(snapshotID: Self.a) == .failure(.nothingTicked))
        // Ticking the folder above restores it (here as /Users, whose only child it is).
        browser.toggle(try node("/Users/k", browser))
        #expect(try self.row("/Users/k/bad\nfolder/x.txt", browser).accessibilityLabel == "x.txt, file, 1 B, restored with its folder")
        #expect(try browser.selection(snapshotID: Self.a).get().paths == ["/Users"])
        // Unticking a sibling leaves nothing that can be named: still not "too many items".
        browser.toggle(try node("/Users/k/fine.txt", browser))
        #expect(browser.selection(snapshotID: Self.a) == .failure(.nothingTicked))
    }

    /// A selection restic can't be given for a reason other than its size says so, never "too many items".
    @Test func aSelectionRefusedForAnotherReasonThanItsSizeHasItsOwnSentence() {
        #expect(RestoreBrowser.problem(for: .tooManyItems) == .tooManyItems)
        #expect(RestoreBrowser.problem(for: .patternsTooLong) == .tooManyItems)
        #expect(RestoreBrowser.problem(for: .notASnapshotID) == .noBackup)
        #expect(RestoreBrowser.problem(for: .unsafeCharacter) == .unsafeName)
        #expect(RestoreBrowser.problem(for: .notAPath) == .notRestorable)
        #expect(RestoreBrowser.problem(for: .inside) == .notRestorable)
        #expect(RestoreForm.Problem.unsafeName.sentence
            == "A ticked item’s path holds a character restic’s command line can’t carry safely. Tick a folder above it instead.")
        #expect(RestoreForm.Problem.notRestorable.sentence
            == "Restorey can’t make one restore of what’s ticked. Tick a folder above it instead.")
    }

    // MARK: Ticks

    @Test func tickingUpdatesTheBoxesAndTheSummary() throws {
        var browser = ready()
        #expect(browser.summary == "Nothing ticked")
        let fabFilter = try node("/Users/k/Documents/FabFilter", browser)
        browser.toggle(fabFilter)
        #expect(try row("/Users/k/Documents/FabFilter", browser).tick == .ticked)
        #expect(try row("/Users/k/Documents/FabFilter/a.ffp", browser).tick == .ticked)
        #expect(try row("/Users/k/Documents", browser).tick == .mixed)
        #expect(try row("/Users/k/Music", browser).tick == .clear)
        // The folder and the two files in it.
        #expect(browser.summary == "3 items ticked, 30 B")
        browser.toggle(try node("/Users/k/Documents/FabFilter/b.ffp", browser))
        #expect(try row("/Users/k/Documents/FabFilter", browser).tick == .mixed)
        #expect(browser.summary == "1 item ticked, 10 B")
        browser.toggle(fabFilter)
        #expect(try row("/Users/k/Documents/FabFilter", browser).tick == .ticked)
        browser.toggle(fabFilter)
        #expect(try row("/Users/k/Documents", browser).tick == .clear)
        #expect(browser.summary == "Nothing ticked")
    }

    // MARK: Another backup

    @Test func anotherBackupKeepsThePlaceAndTheTicksItHasAndSaysHowManyWent() throws {
        var browser = ready()
        browser.open(try node("/Users/k/Documents/FabFilter", browser))
        browser.toggle(try node("/Users/k/Documents/FabFilter/a.ffp", browser))
        browser.toggle(try node("/Users/k/Documents/notes.txt", browser))
        browser.backupChanged(to: Self.b)
        // Held while the new backup's contents are read: nothing shows, nothing is ticked yet.
        #expect(browser.tree == nil)
        #expect(browser.columns.isEmpty)
        #expect(browser.droppedText == nil)
        browser.arrived(Self.treeB, for: Self.b)
        #expect(columnPaths(browser) == ["/", "/Users", "/Users/k", "/Users/k/Documents", "/Users/k/Documents/FabFilter"])
        #expect(try row("/Users/k/Documents/FabFilter/a.ffp", browser).tick == .ticked)
        #expect(browser.ticks.count == 1)
        #expect(browser.dropped == 1)
        #expect(browser.droppedText == "1 ticked item isn’t in this backup, so it was left out.")
    }

    @Test func aPlaceTheNewBackupLacksOpensAtTheNearestFolderItHas() throws {
        var browser = ready()
        browser.open(try node("/Users/k/Music/sub/x.mp3", browser))
        browser.toggle(try node("/Users/k/Music/sub/x.mp3", browser))
        browser.toggle(try node("/Users/k/Documents/notes.txt", browser))
        browser.backupChanged(to: Self.b)
        browser.arrived(Self.treeB, for: Self.b)
        #expect(columnPaths(browser) == ["/", "/Users", "/Users/k", "/Users/k/Music"])
        #expect(browser.chosenFile == nil)
        #expect(browser.droppedText == "2 ticked items aren’t in this backup, so they were left out.")
    }

    @Test func ticksHeldThroughABackupNeverReadCarryOnToTheNext() throws {
        var browser = ready()
        browser.toggle(try node("/Users/k/Documents/FabFilter/a.ffp", browser))
        browser.backupChanged(to: Self.b)
        browser.backupChanged(to: Self.c)
        browser.arrived(Self.treeB, for: Self.c)
        #expect(try row("/Users/k/Documents/FabFilter/a.ffp", browser).tick == .ticked)
        #expect(browser.dropped == 0)
        #expect(browser.droppedText == nil)
    }

    @Test func everythingTickedCarriesAsEverything() throws {
        var browser = ready()
        browser.toggle(try node("/Users", browser))
        browser.toggle(try node("/Volumes", browser))
        #expect(browser.ticks.isEverything)
        browser.backupChanged(to: Self.b)
        browser.arrived(Self.treeB, for: Self.b)
        #expect(browser.ticks.isEverything)
    }

    @Test func choosingTheSameBackupAgainChangesNothing() throws {
        var browser = ready()
        browser.toggle(try node("/Users/k/Documents/notes.txt", browser))
        browser.backupChanged(to: Self.a)
        #expect(browser.tree != nil)
        #expect(browser.ticks.count == 1)
    }

    @Test func anAnswerForABackupNoLongerChosenIsIgnored() {
        var browser = RestoreBrowser(home: Self.home, locale: Self.locale)
        browser.backupChanged(to: Self.a)
        browser.backupChanged(to: Self.b)
        browser.arrived(Self.treeA, for: Self.a)
        #expect(browser.tree == nil)
        browser.failed("The repository can’t be reached.", for: Self.a)
        guard case .reading = browser.contents else {
            Issue.record("A failure for another backup was taken")
            return
        }
        browser.arrived(Self.treeB, for: Self.b)
        #expect(browser.tree != nil)
        #expect(browser.snapshotID == Self.b)
    }

    // MARK: Restoring what is ticked

    @Test func whatARestoreIsAskedFor() throws {
        var browser = ready()
        #expect(browser.selection(snapshotID: Self.a) == .failure(.nothingTicked))
        browser.toggle(try node("/Users/k/Documents/notes.txt", browser))
        #expect(try browser.selection(snapshotID: Self.a).get().paths == ["/Users/k/Documents/notes.txt"])
        browser.toggle(try node("/Users/k/Documents/FabFilter", browser))
        // In the backup's order, a ticked folder standing for what is in it.
        #expect(try browser.selection(snapshotID: Self.a).get().paths
            == ["/Users/k/Documents/FabFilter", "/Users/k/Documents/notes.txt"])
        // Asked for another backup than the one shown: nothing to restore from.
        #expect(browser.selection(snapshotID: Self.b) == .failure(.noBackup))
    }

    @Test func everythingTickedIsARestoreOfEverything() throws {
        var browser = ready()
        browser.toggle(try node("/Users", browser))
        browser.toggle(try node("/Volumes", browser))
        #expect(try browser.selection(snapshotID: Self.a).get() == RestoreSelection(snapshotID: Self.a, paths: []))
    }

    @Test func tooManySeparateItemsAreRefusedWithAdvice() throws {
        let files = (0...RestoreSelection.itemLimit + 1).map { Self.entry(2, "file \($0)", .file) }
        // A second top-level folder, so ticking Big isn't everything.
        var browser = ready(BackupTree(entries: [Self.entry(1, "Big")] + files + [Self.entry(1, "Other")]))
        let big = try node("/Big", browser)
        browser.toggle(big)
        #expect(try browser.selection(snapshotID: Self.a).get().paths == ["/Big"])
        // Unticking one leaves the other 1,001 to be named one by one.
        browser.toggle(try node("/Big/file 0", browser))
        #expect(browser.ticks.count == RestoreSelection.itemLimit + 1)
        #expect(browser.selection(snapshotID: Self.a) == .failure(.tooManyItems))
    }

    /// Whether Restore can be pressed is asked on every render of the window. Over the item limit it is known from the
    /// count alone, and otherwise worked out once per change of ticks, never by building every path again (final
    /// review, Minor 2). The bounds are far above what the check costs and far below what rebuilding costs.
    @Test(.timeLimit(.minutes(1))) func whetherRestoreCanBePressedIsCheapOnEveryRender() throws {
        let files = (0..<50_000).map { Self.entry(2, "file \($0)", .file) }
        var browser = ready(BackupTree(entries: [Self.entry(1, "Big")] + files + [Self.entry(1, "Other")]))
        browser.toggle(try node("/Big", browser))
        browser.toggle(try node("/Big/file 0", browser))
        #expect(browser.ticks.count == 49_999)
        let clock = ContinuousClock()
        var refused = 0
        let overLimit = clock.measure {
            for _ in 0..<200 where browser.selection(snapshotID: Self.a) == .failure(.tooManyItems) { refused += 1 }
        }
        #expect(refused == 200)
        #expect(overLimit < .milliseconds(500), "\(overLimit)")

        // Within the limit: 1,000 separate items, asked about 2,000 times.
        var within = ready(BackupTree(entries: [Self.entry(1, "Big")]
            + (0...RestoreSelection.itemLimit).map { Self.entry(2, "file \($0)", .file) } + [Self.entry(1, "Other")]))
        within.toggle(try node("/Big", within))
        within.toggle(try node("/Big/file 0", within))
        #expect(within.ticks.count == RestoreSelection.itemLimit)
        var made = 0
        let underLimit = clock.measure {
            for _ in 0..<2_000 where (try? within.selection(snapshotID: Self.a).get())?.paths.count == RestoreSelection.itemLimit {
                made += 1
            }
        }
        #expect(made == 2_000)
        #expect(underLimit < .milliseconds(500), "\(underLimit)")
    }

    @Test func noContentsIsNoSelection() {
        var browser = RestoreBrowser(home: Self.home, locale: Self.locale)
        browser.backupChanged(to: Self.a)
        #expect(browser.selection(snapshotID: Self.a) == .failure(.noBackup))
    }

    // MARK: Reading and failing

    private func progress(_ read: Int, of expected: Int?, id: String = RestoreBrowserTests.a) -> IndexProgress {
        IndexProgress(planID: UUID(), snapshotID: id, read: read, expected: expected)
    }

    /// Before any backup's contents are asked for, the browser isn't reading: nothing would ever answer it, and the
    /// window would say "Reading…" for ever (final review: switching to a plan whose chosen backup has the same ID).
    @Test func aBrowserNotYetAskedForABackupIsNotReading() {
        var browser = RestoreBrowser(home: Self.home, locale: Self.locale)
        #expect(browser.snapshotID == nil)
        if case .reading = browser.contents { Issue.record("A browser no backup was asked for says it is reading") }
        #expect(browser.progressText(nil) == nil)
        browser.retry()
        browser.arrived(Self.treeA, for: Self.a)
        browser.failed("The repository can’t be reached.", for: Self.a)
        if case .reading = browser.contents { Issue.record("A browser no backup was asked for says it is reading") }
        #expect(browser.tree == nil)
        #expect(browser.unavailableText == nil)
        // Asked for one, it reads.
        browser.backupChanged(to: Self.a)
        #expect(browser.progressText(nil) == "Reading this backup’s contents…")
    }

    @Test func theLineWhileTheContentsAreRead() {
        var browser = RestoreBrowser(home: Self.home, locale: Self.locale)
        browser.backupChanged(to: Self.a)
        let text = { browser.progressText($0) }
        #expect(text(nil) == "Reading this backup’s contents…")
        #expect(text(progress(0, of: 1_400_000)) == "Reading this backup’s contents…")
        #expect(text(progress(640_000, of: 1_400_000)) == "Reading this backup’s contents… 640,000 of about 1.4 million items")
        #expect(text(progress(640_000, of: nil)) == "Reading this backup’s contents… 640,000 items")
        #expect(text(progress(1, of: nil)) == "Reading this backup’s contents… 1 item")
        #expect(text(progress(1_000, of: 85_321)) == "Reading this backup’s contents… 1,000 of about 85,000 items")
        #expect(text(progress(1_000, of: 2_000_000)) == "Reading this backup’s contents… 1,000 of about 2 million items")
        #expect(text(progress(40, of: 57)) == "Reading this backup’s contents… 40 of about 57 items")
        // Past the backup's own count (it is "about"): the count alone.
        #expect(text(progress(1_500_000, of: 1_400_000)) == "Reading this backup’s contents… 1,500,000 items")
        // Another backup's read (the setting's) says nothing about this one.
        #expect(text(progress(640_000, of: nil, id: Self.b)) == "Reading this backup’s contents…")
        browser.arrived(Self.treeA, for: Self.a)
        #expect(text(progress(640_000, of: nil)) == nil)
    }

    @Test func whenTheContentsCantBeReadItSaysWhyAndOffersThePath() {
        var browser = RestoreBrowser(home: Self.home, locale: Self.locale)
        browser.backupChanged(to: Self.a)
        browser.failed("The repository can’t be reached.", for: Self.a)
        #expect(browser.contents.unavailableSentence == "The repository can’t be reached.")
        #expect(browser.unavailableText
            == "The repository can’t be reached. You can still restore a folder or file by typing its path.")
        #expect(browser.tree == nil)
        // Read again afterwards (Try Again), they arrive as usual.
        browser.retry()
        guard case .reading = browser.contents else {
            Issue.record("Not reading again")
            return
        }
        browser.arrived(Self.treeA, for: Self.a)
        #expect(browser.tree != nil)
    }

    @Test func anIndexFileTheAppCantOpenHasASentence() {
        #expect(RestoreBrowser.sentence(for: .unreadable)
            == "Restorey couldn’t open what it read of this backup’s contents.")
        for error in [SnapshotIndexError.wrongVersion, .wrongSnapshot, .truncated, .unauthentic] {
            #expect(RestoreBrowser.sentence(for: error) == RestoreBrowser.sentence(for: .unreadable))
        }
    }

    // MARK: Search

    @Test func searchShowsMatchesWithTheirFoldersAndTicksThere() throws {
        var browser = ready()
        browser.searchText = "NOTES"
        let found = try RestoreBrowser.search(#require(browser.tree), "NOTES")
        browser.searchFound(found, for: "NOTES", in: Self.a)
        let rows = browser.searchRows(format: format)
        #expect(rows.map(\.name) == ["notes.txt"])
        #expect(rows.map(\.folder) == ["~/Documents"])
        #expect(!browser.searchCapped)
        browser.toggle(rows[0].id)
        #expect(browser.searchRows(format: format)[0].tick == .ticked)
    }

    @Test func choosingASearchRowShowsItInTheColumns() throws {
        var browser = ready()
        browser.searchText = "x.mp3"
        browser.searchFound(try RestoreBrowser.search(#require(browser.tree), "x.mp3"), for: "x.mp3", in: Self.a)
        browser.reveal(browser.searchRows(format: format)[0].id)
        #expect(browser.searchText.isEmpty)
        #expect(browser.searchResults == nil)
        #expect(columnPaths(browser) == ["/", "/Users", "/Users/k", "/Users/k/Music", "/Users/k/Music/sub"])
        #expect(browser.chosenFile == (try node("/Users/k/Music/sub/x.mp3", browser)))
    }

    @Test func onlyTheNewestSearchIsShown() throws {
        var browser = ready()
        browser.searchText = "not"
        browser.searchText = "notes"
        let tree = try #require(browser.tree)
        // The answer for "not" arrives after the text changed: dropped.
        browser.searchFound(RestoreBrowser.search(tree, "not"), for: "not", in: Self.a)
        #expect(browser.searchResults == nil)
        // An answer for another backup: dropped.
        browser.searchFound(RestoreBrowser.search(tree, "notes"), for: "notes", in: Self.b)
        #expect(browser.searchResults == nil)
        browser.searchFound(RestoreBrowser.search(tree, "notes"), for: "notes", in: Self.a)
        #expect(browser.searchResults?.count == 1)
        // Clearing the text clears the results.
        browser.searchText = "  "
        #expect(browser.searchResults == nil)
        #expect(!browser.isSearching)
    }

    @Test func searchShowsAtMostFiveHundredAndSaysSo() throws {
        let files = (0..<600).map { Self.entry(2, "match \($0)", .file) }
        var browser = ready(BackupTree(entries: [Self.entry(1, "Big")] + files))
        browser.searchText = "match"
        let found = try RestoreBrowser.search(#require(browser.tree), "match")
        #expect(found.count == RestoreBrowser.searchLimit + 1)
        browser.searchFound(found, for: "match", in: Self.a)
        #expect(browser.searchRows(format: format).count == 500)
        #expect(browser.searchCapped)
        #expect(browser.searchCappedText == "Showing the first 500 matches. Type more of the name to narrow them.")
    }

    @Test func anotherBackupClearsTheResultsButKeepsTheText() throws {
        var browser = ready()
        browser.searchText = "notes"
        browser.searchFound(try RestoreBrowser.search(#require(browser.tree), "notes"), for: "notes", in: Self.a)
        browser.backupChanged(to: Self.b)
        #expect(browser.searchResults == nil)
        #expect(browser.searchText == "notes")
    }
}
