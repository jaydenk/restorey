import Foundation
import Testing
@testable import RestoreyCore

/// A backup's contents in memory (design of 8 Dec 2026): folders' children, tick boxes that stand for what is under
/// them, and search by name.
struct BackupTreeTests {
    private static func entry(_ depth: UInt16, _ name: String, _ kind: IndexEntry.Kind = .folder, size: Int64 = 0) -> IndexEntry {
        IndexEntry(depth: depth, kind: kind, size: size, modified: Date(timeIntervalSince1970: 0), name: name)
    }

    /// /Users/k/{Documents/{FabFilter/{a.ffp,b.ffp}, notes.txt, Résumé.pdf}, Music/notes.txt, bad\nname}, /Volumes
    private static let tree = BackupTree(entries: [
        entry(1, "Users"),
        entry(2, "k"),
        entry(3, "Documents"),
        entry(4, "FabFilter"),
        entry(5, "a.ffp", .file, size: 10),
        entry(5, "b.ffp", .file, size: 20),
        entry(4, "Résumé.pdf", .file, size: 300),
        entry(4, "notes.txt", .file, size: 4),
        entry(3, "Music"),
        entry(4, "notes.txt", .file, size: 5),
        entry(3, "bad\nname", .file, size: 1),
        entry(1, "Volumes"),
    ])

    private func node(_ path: String, in tree: BackupTree = BackupTreeTests.tree) throws -> BackupTree.Node {
        try #require(tree.node(atPath: path), "\(path)")
    }

    private func names(_ nodes: [BackupTree.Node], in tree: BackupTree = BackupTreeTests.tree) -> [String] {
        nodes.map { tree.entry($0).name }
    }

    @Test func foldersHaveTheirChildrenInOrder() throws {
        let tree = Self.tree
        #expect(names(tree.children(of: BackupTree.root)) == ["Users", "Volumes"])
        #expect(names(tree.children(of: try node("/Users/k"))) == ["Documents", "Music", "bad\nname"])
        #expect(names(tree.children(of: try node("/Users/k/Documents"))) == ["FabFilter", "Résumé.pdf", "notes.txt"])
        #expect(tree.children(of: try node("/Volumes")).isEmpty)
        #expect(tree.children(of: try node("/Users/k/Music/notes.txt")).isEmpty)
        #expect(tree.count == 12)
    }

    @Test func pathsAndParentsGoBothWays() throws {
        let tree = Self.tree
        let file = try node("/Users/k/Documents/FabFilter/b.ffp")
        #expect(tree.path(of: file) == "/Users/k/Documents/FabFilter/b.ffp")
        #expect(tree.path(of: tree.parent(of: file)) == "/Users/k/Documents/FabFilter")
        #expect(tree.parent(of: try node("/Users")) == BackupTree.root)
        #expect(tree.path(of: BackupTree.root) == "/")
        #expect(tree.node(atPath: "/") == BackupTree.root)
        #expect(tree.node(atPath: "/Users/k/Nope") == nil)
        #expect(tree.node(atPath: "/Users/k/Documents/notes.txt/x") == nil)
        #expect(tree.node(atPath: "Users") == nil)
    }

    @Test func tickingAFolderTicksEverythingInIt() throws {
        let tree = Self.tree
        var ticks = BackupTree.Ticks()
        #expect(ticks.isEmpty)
        ticks.set(try node("/Users/k/Documents"), ticked: true, in: tree)
        #expect(ticks.state(of: try node("/Users/k/Documents"), in: tree) == .ticked)
        #expect(ticks.state(of: try node("/Users/k/Documents/FabFilter/a.ffp"), in: tree) == .ticked)
        #expect(ticks.state(of: try node("/Users/k"), in: tree) == .mixed)
        #expect(ticks.state(of: try node("/Users"), in: tree) == .mixed)
        #expect(ticks.state(of: try node("/Users/k/Music"), in: tree) == .clear)
        #expect(ticks.state(of: try node("/Volumes"), in: tree) == .clear)
        #expect(ticks.selectedPaths(in: tree) == ["/Users/k/Documents"])
        #expect(ticks.totals(in: tree) == BackupTree.Totals(items: 6, bytes: 334))
    }

    @Test func untickingOneThingInATickedFolderLeavesTheRest() throws {
        let tree = Self.tree
        var ticks = BackupTree.Ticks()
        ticks.set(try node("/Users/k/Documents"), ticked: true, in: tree)
        ticks.set(try node("/Users/k/Documents/FabFilter/a.ffp"), ticked: false, in: tree)
        #expect(ticks.state(of: try node("/Users/k/Documents"), in: tree) == .mixed)
        #expect(ticks.state(of: try node("/Users/k/Documents/FabFilter"), in: tree) == .mixed)
        #expect(ticks.state(of: try node("/Users/k/Documents/FabFilter/a.ffp"), in: tree) == .clear)
        #expect(ticks.selectedPaths(in: tree) == [
            "/Users/k/Documents/FabFilter/b.ffp", "/Users/k/Documents/Résumé.pdf", "/Users/k/Documents/notes.txt",
        ])
        // Ticking it again is the folder once more, not four separate things.
        ticks.set(try node("/Users/k/Documents/FabFilter/a.ffp"), ticked: true, in: tree)
        #expect(ticks.selectedPaths(in: tree) == ["/Users/k/Documents"])
    }

    @Test func tickingEveryChildIsTheFolderAndEverythingIsTheRoot() throws {
        let tree = Self.tree
        var ticks = BackupTree.Ticks()
        ticks.set(try node("/Users/k/Documents/FabFilter/a.ffp"), ticked: true, in: tree)
        ticks.set(try node("/Users/k/Documents/FabFilter/b.ffp"), ticked: true, in: tree)
        #expect(ticks.selectedPaths(in: tree) == ["/Users/k/Documents/FabFilter"])
        ticks.set(try node("/Users"), ticked: true, in: tree)
        #expect(!ticks.isEverything)
        ticks.set(try node("/Volumes"), ticked: true, in: tree)
        #expect(ticks.isEverything)
        #expect(ticks.selectedPaths(in: tree).isEmpty)
        #expect(ticks.state(of: BackupTree.root, in: tree) == .ticked)
        #expect(ticks.totals(in: tree) == BackupTree.Totals(items: 12, bytes: 340))
        ticks.set(BackupTree.root, ticked: false, in: tree)
        #expect(ticks.isEmpty && !ticks.isEverything)
    }

    @Test func untickingAFolderClearsWhatWasTickedInIt() throws {
        let tree = Self.tree
        var ticks = BackupTree.Ticks()
        ticks.set(try node("/Users/k/Documents/notes.txt"), ticked: true, in: tree)
        ticks.set(try node("/Users/k/Music/notes.txt"), ticked: true, in: tree)
        ticks.set(try node("/Users/k/Documents"), ticked: false, in: tree)
        // Music held one thing, which was ticked: that is the folder.
        #expect(ticks.selectedPaths(in: tree) == ["/Users/k/Music"])
    }

    /// A name restic's command line can't carry has no box of its own; ticking its folder brings it back.
    @Test func aNameWithAControlCharacterIsCoveredOnlyByItsFolder() throws {
        let tree = Self.tree
        let bad = try node("/Users/k/bad\nname")
        #expect(!tree.canTick(bad))
        #expect(tree.canTick(try node("/Users/k/Documents/Résumé.pdf")))
        var ticks = BackupTree.Ticks()
        ticks.set(bad, ticked: true, in: tree)
        #expect(ticks.isEmpty)
        ticks.set(try node("/Users/k"), ticked: true, in: tree)
        #expect(ticks.state(of: bad, in: tree) == .ticked)
        // Unticking a sibling leaves it out: it can't be named on its own.
        ticks.set(try node("/Users/k/Music"), ticked: false, in: tree)
        #expect(ticks.selectedPaths(in: tree) == ["/Users/k/Documents"])
        #expect(ticks.state(of: bad, in: tree) == .clear)
    }

    /// Whether an entry can be ticked by itself is a property of its whole path, not its own name: restic's command line
    /// can't carry a clean name inside a folder whose name it can't carry either (final review I1).
    @Test func anEntryInsideAFolderWithAControlCharacterCantBeTickedByItself() throws {
        // /top/{bad\nfolder/{x.txt, deeper/y.txt}, fine.txt}, /other
        let tree = BackupTree(entries: [
            Self.entry(1, "top"),
            Self.entry(2, "bad\nfolder"),
            Self.entry(3, "x.txt", .file, size: 1),
            Self.entry(3, "deeper"),
            Self.entry(4, "y.txt", .file, size: 2),
            Self.entry(2, "fine.txt", .file, size: 4),
            Self.entry(1, "other"),
        ])
        let x = try node("/top/bad\nfolder/x.txt", in: tree)
        let deeper = try node("/top/bad\nfolder/deeper", in: tree)
        let y = try node("/top/bad\nfolder/deeper/y.txt", in: tree)
        let fine = try node("/top/fine.txt", in: tree)
        let top = try node("/top", in: tree)
        #expect(!tree.canTick(x))
        #expect(!tree.canTick(deeper))
        #expect(!tree.canTick(y))
        #expect(tree.canTick(fine))
        #expect(tree.canTick(top))

        var ticks = BackupTree.Ticks()
        ticks.set(x, ticked: true, in: tree)
        #expect(ticks.isEmpty)
        // A folder above the badly named one covers everything in it.
        ticks.set(top, ticked: true, in: tree)
        #expect(ticks.state(of: y, in: tree) == .ticked)
        #expect(ticks.selectedPaths(in: tree) == ["/top"])
        // Unticking something inside the badly named folder can't be done by itself either: the folder above stays.
        ticks.set(y, ticked: false, in: tree)
        #expect(ticks.selectedPaths(in: tree) == ["/top"])
        // Unticking a sibling gives way to the tickable rest only, which is nothing here: no path that restic can't
        // carry is ever named.
        ticks.set(fine, ticked: false, in: tree)
        #expect(ticks.isEmpty)
        #expect(ticks.state(of: x, in: tree) == .clear)
        // Every tickable child ticked is the folder, which brings the badly named one back with it.
        ticks.set(fine, ticked: true, in: tree)
        #expect(ticks.selectedPaths(in: tree) == ["/top"])
        #expect(ticks.state(of: x, in: tree) == .ticked)
        #expect(ticks.selectedPaths(in: tree).allSatisfy { RestoreSelection(snapshotID: String(repeating: "a", count: 64), paths: [$0]) != nil })
    }

    @Test func ticksCarryToAnotherBackupWhereThePathsExist() throws {
        let tree = Self.tree
        var ticks = BackupTree.Ticks()
        ticks.set(try node("/Users/k/Documents/FabFilter"), ticked: true, in: tree)
        ticks.set(try node("/Users/k/Music/notes.txt"), ticked: true, in: tree)
        let other = BackupTree(entries: [
            Self.entry(1, "Users"), Self.entry(2, "k"), Self.entry(3, "Documents"), Self.entry(4, "FabFilter"),
            Self.entry(5, "c.ffp", .file, size: 1), Self.entry(4, "other.txt", .file, size: 1),
        ])
        let carried = ticks.carried(from: tree, to: other)
        #expect(carried.dropped == 1)
        #expect(carried.ticks.selectedPaths(in: other) == ["/Users/k/Documents/FabFilter"])
    }

    @Test func searchIsByNameIgnoringCaseAndAccentsInTreeOrder() throws {
        let tree = Self.tree
        #expect(names(tree.search("NOTES", limit: 10)) == ["notes.txt", "notes.txt"])
        #expect(tree.search("notes", limit: 10).map(tree.path(of:)) == ["/Users/k/Documents/notes.txt", "/Users/k/Music/notes.txt"])
        #expect(names(tree.search("resume", limit: 10)) == ["Résumé.pdf"])
        #expect(names(tree.search("RÉSUMÉ", limit: 10)) == ["Résumé.pdf"])
        #expect(names(tree.search(".ffp", limit: 1)) == ["a.ffp"])
        #expect(tree.search("zzz", limit: 10).isEmpty)
        // As macOS stores names (a letter and a combining mark), in other scripts, and letters folding keeps.
        let other = BackupTree(entries: [
            Self.entry(1, "Re\u{301}sume\u{301} NFD.pdf", .file), Self.entry(1, "日本語のメモ.txt", .file),
            Self.entry(1, "Straße Ærø.txt", .file), Self.entry(1, "ÀÉÎÕÜ Ñandú ÿ.txt", .file),
        ])
        #expect(other.search("resume nfd", limit: 10).count == 1)
        #expect(other.search("メモ", limit: 10).count == 1)
        #expect(other.search("straße", limit: 10).count == 1)
        #expect(other.search("ærø", limit: 10).count == 1)
        #expect(other.search("aeiou nandu y", limit: 10).count == 1)
        // The quick fold agrees with the text fold on every Latin-1 letter.
        for scalar in (0xC0...0xFF).compactMap(Unicode.Scalar.init) {
            let name = "x\(Character(scalar))x"
            let folded = name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            let single = BackupTree(entries: [Self.entry(1, name, .file)])
            #expect(single.search(folded, limit: 1).count == 1, "\(name) as \(folded)")
        }
        #expect(tree.search("  ", limit: 10).isEmpty)
    }

    // MARK: Hidden items (owner's hand check, 9 Dec 2026)

    /// /Users/k/{.config/{app/settings.json}, .zshrc, Documents/.DS_Store, notes.txt}
    private static let dotted = BackupTree(entries: [
        entry(1, "Users"),
        entry(2, "k"),
        entry(3, ".config"),
        entry(4, "app"),
        entry(5, "settings.json", .file, size: 7),
        entry(3, ".zshrc", .file, size: 3),
        entry(3, "Documents"),
        entry(4, ".DS_Store", .file, size: 6),
        entry(3, "notes.txt", .file, size: 4),
    ])

    @Test func aNameBeginningWithADotIsHiddenAndSoIsEverythingInsideIt() throws {
        let tree = Self.dotted
        let config = try node("/Users/k/.config", in: tree)
        let app = try node("/Users/k/.config/app", in: tree)
        let settings = try node("/Users/k/.config/app/settings.json", in: tree)
        let documents = try node("/Users/k/Documents", in: tree)
        #expect(tree.isHidden(config))
        #expect(tree.isHidden(try node("/Users/k/.zshrc", in: tree)))
        #expect(tree.isHidden(try node("/Users/k/Documents/.DS_Store", in: tree)))
        // Its own name decides whether a row is marked hidden; the folders above decide whether it can be seen.
        #expect(!tree.isHidden(app))
        #expect(tree.isConcealed(app))
        #expect(tree.isConcealed(settings))
        #expect(!tree.isHidden(documents))
        #expect(!tree.isConcealed(documents))
        #expect(!tree.isHidden(BackupTree.root))
        #expect(!tree.isConcealed(BackupTree.root))
    }

    @Test func searchCanLeaveOutHiddenItemsAndWhatIsInsideThem() {
        let tree = Self.dotted
        #expect(names(tree.search("s", limit: 20), in: tree) == [
            "Users", "settings.json", ".zshrc", "Documents", ".DS_Store", "notes.txt",
        ])
        let shown = tree.scan(for: "s", limit: 20, includingHidden: false)
        #expect(names(shown.nodes, in: tree) == ["Users", "Documents", "notes.txt"])
        #expect(shown.scanned == tree.count)
        #expect(!shown.cancelled)
    }

    @Test func aScanSaysHowManyEntriesItLookedAtAndStopsAtItsLimit() {
        let files = (0..<100).map { Self.entry(1, "match \($0)", .file) }
        let tree = BackupTree(entries: files)
        let scan = tree.scan(for: "match", limit: 10)
        #expect(scan.nodes.count == 10)
        #expect(scan.scanned == 10)
        #expect(tree.scan(for: "nothing", limit: 10).scanned == 100)
    }

    /// An obsolete search (the text changed) stops within a few thousand entries rather than reading every name.
    @Test func aCancelledScanStopsEarly() {
        let files = (0..<50_000).map { Self.entry(1, "file \($0)", .file) }
        let tree = BackupTree(entries: files)
        var asked = 0
        let scan = tree.scan(for: "no such name", limit: 500) {
            asked += 1
            return asked >= 2
        }
        #expect(scan.cancelled)
        #expect(scan.nodes.isEmpty)
        #expect(scan.scanned == 2 * BackupTree.cancellationStride)
        #expect(scan.scanned < tree.count)
        // Never cancelled, it reads every name.
        #expect(tree.scan(for: "no such name", limit: 500) { false }.scanned == tree.count)
    }

    // MARK: A home folder's worth

    /// 1.4 million entries, as the owner's home-folder backup has (measured 8 Dec 2026): 260,000 folders to depth 12.
    private static func large() -> [IndexEntry] {
        var entries: [IndexEntry] = []
        entries.reserveCapacity(1_400_000)
        var folder = 0
        var file = 0
        func fill(depth: UInt16) {
            // Folders with a handful of files each, a few wide and deep.
            while entries.count < 1_390_000, folder < 260_000 {
                folder += 1
                entries.append(entry(depth, "folder-\(folder)"))
                for _ in 0..<4 {
                    file += 1
                    entries.append(entry(depth + 1, "document-\(file)-résumé.txt", .file, size: 1000))
                }
                if depth < 12, folder % 3 != 0 { fill(depth: depth + 1) } else { return }
            }
        }
        while entries.count < 1_390_000, folder < 260_000 { fill(depth: 2) }
        var out = [entry(1, "Users")] + entries
        out.append(entry(2, "big"))
        for index in 0..<10_000 { out.append(entry(3, "item-\(index).dat", .file, size: 1)) }
        return out
    }

    /// On its own only (`scripts/ci.sh` runs it by itself with RESTOREY_TIMING_TESTS=1; a plain `swift test` skips
    /// it). It works a core hard (half a minute on CI) and its limits are wall-clock: beside 1,700 other tests on CI's 3
    /// to 4 cores it measured open 6.5 s and search 5.2 s, and held a thread other tests' deadlines were waiting for
    /// (`NetworkQualityTests.aRunPastTheBoundTimesOutAndIsKilled` took 12.5 s against 8 s in two of PR 14's runs).
    @Test(.timeLimit(.minutes(2)), .enabled(if: ProcessInfo.processInfo.environment["RESTOREY_TIMING_TESTS"] == "1"))
    func aHomeFoldersIndexOpensBrowsesTicksAndSearchesQuickly() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("restorey-tree-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let id = String(repeating: "ab", count: 32)
        let file = directory.appendingPathComponent("\(id).listing", isDirectory: false)
        let entries = Self.large()
        let plan = UUID(), key = SnapshotIndex.makeKey()
        let writer = try SnapshotIndexWriter(snapshotID: id, planID: plan, key: key, partial: file.appendingPathExtension("partial"))
        for entry in entries { try writer.append(entry) }
        _ = try writer.finish(renamingTo: file)

        let clock = ContinuousClock()
        var tree: BackupTree?
        // The agent decrypts (`SnapshotIndex.decrypt`) and the app parses what it is sent: both are timed together.
        let open = try clock.measure {
            let compressed = try SnapshotIndex.decrypt(file, key: key, planID: plan, expecting: id)
            tree = BackupTree(try SnapshotIndex.parse(compressed: compressed, expecting: id))
        }
        let loaded = try #require(tree)
        #expect(loaded.count == entries.count)
        let big = try #require(loaded.node(atPath: "/Users/big"))
        var children: [BackupTree.Node] = []
        let list = clock.measure { children = loaded.children(of: big) }
        #expect(children.count == 10_000)
        var ticks = BackupTree.Ticks()
        let tick = clock.measure {
            ticks.set(BackupTree.root, ticked: true, in: loaded)
            for child in children.prefix(100) { _ = ticks.state(of: child, in: loaded) }
            _ = ticks.totals(in: loaded)
        }
        var found: [BackupTree.Node] = [0]
        let search = clock.measure { found = loaded.search("no such name anywhere", limit: 500) }
        #expect(found.isEmpty)
        var accented: [BackupTree.Node] = []
        let fold = clock.measure { accented = loaded.search("RESUME", limit: 500) }
        #expect(accented.count == 500)
        print("BACKUP-TREE-TIMINGS entries \(entries.count): open \(open), list 10,000 \(list), tick root + 100 states \(tick), search (no match) \(search), search (accents, 500 found) \(fold)")
        #expect(list < .milliseconds(50))
        #expect(tick < .milliseconds(50))
        // Measured 8 Dec 2026 on the owner's Mac: optimised (as released) open 0.05 s and this search 0.06 s;
        // unoptimised (as tests and the development build run) this search 2.3 s, and open 2.8 s alone on 10 Dec
        // (with the listing's decryption). Every name here has an accent, the slow case: real names are mostly plain
        // ASCII. The design's limits are the optimised build's; the unoptimised ones only catch a change that makes
        // the work several times slower, with room for CI's slower runner.
        #if DEBUG
        #expect(open < .seconds(8))
        #expect(search < .seconds(6))
        #else
        #expect(open < .seconds(4))
        #expect(search < .milliseconds(1500))
        #endif
        print("BACKUP-TREE-TIMINGS judged")
    }
}
