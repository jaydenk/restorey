import Foundation
import Testing
@testable import RestoreyCore

/// What a restore is asked for (design of 8 Dec 2026): a snapshot's full ID and, for one item, its absolute path.
struct RestoreSelectionTests {
    private static let id = String(repeating: "ab", count: 32)

    @Test(arguments: ["latest", String(repeating: "a", count: 63), String(repeating: "AB", count: 32), ""])
    func anIDThatIsNotAFullOneIsRefused(_ id: String) {
        #expect(RestoreSelection(snapshotID: id, path: nil) == nil)
    }

    @Test(arguments: ["a/b", "/a/../b", "/a/./b", "/a//b", "/a/", "", "/..", "relative"])
    func aPathThatIsNotAPlainAbsoluteOneIsRefused(_ path: String) {
        #expect(RestoreSelection(snapshotID: Self.id, path: path) == nil)
    }

    @Test func theRootAndNoPathBothMeanEverything() throws {
        for path in ["/", nil] as [String?] {
            let selection = try #require(RestoreSelection(snapshotID: Self.id, path: path))
            #expect(selection.path == nil)
            #expect(selection.itemName == nil)
            #expect(selection.sharedFolder == nil)
            #expect(selection.includePatterns.isEmpty)
        }
    }

    @Test func anItemIsItsParentAndAPatternForItsName() throws {
        let nested = try #require(RestoreSelection(snapshotID: Self.id, path: "/Users/k/Documents/FabFilter"))
        #expect(nested.itemName == "FabFilter")
        #expect(nested.sharedFolder == "/Users/k/Documents")
        #expect(nested.includePatterns == ["/FabFilter"])
        let top = try #require(RestoreSelection(snapshotID: Self.id, path: "/Volumes"))
        #expect(top.sharedFolder == "/")
        #expect(top.includePatterns == ["/Volumes"])
    }

    @Test func patternCharactersInTheNameAreEscaped() throws {
        let selection = try #require(RestoreSelection(snapshotID: Self.id, path: #"/a/we[i]rd *?\ name é"#))
        #expect(selection.includePatterns == [#"/we\[i]rd \*\?\\ name é"#])
        #expect(selection.itemName == #"we[i]rd *?\ name é"#)
    }

    @Test func itRoundTripsAndDecodingChecksItAgain() throws {
        let selection = try #require(RestoreSelection(snapshotID: Self.id, path: "/a/b"))
        let data = try JSONEncoder().encode(selection)
        #expect(try JSONDecoder().decode(RestoreSelection.self, from: data) == selection)
        let bad = Data(#"{"snapshotID":"latest","path":"/a"}"#.utf8)
        #expect(throws: (any Error).self) { try JSONDecoder().decode(RestoreSelection.self, from: bad) }
    }

    @Test func theOperationRoundTripsAsItsSummary() throws {
        let selection = try #require(RestoreSelection(snapshotID: Self.id, path: "/a/b"))
        let op = ResticOperation.restore(selection.items)
        let data = try JSONEncoder().encode(op)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["type"] as? String == "restore")
        #expect(object["snapshotID"] as? String == Self.id)
        #expect(object["count"] as? Int == 1)
        #expect(object["names"] as? [String] == ["b"])
        #expect(object["sharedFolder"] as? String == "/a")
        #expect(try JSONDecoder().decode(ResticOperation.self, from: data) == op)
        #expect(op.logSlug == "restore")
        let everything = ResticOperation.restore(try #require(RestoreSelection(snapshotID: Self.id, path: nil)).items)
        #expect(try JSONDecoder().decode(ResticOperation.self, from: JSONEncoder().encode(everything)) == everything)
    }

    // MARK: Several items (design of 8 Dec 2026, browsing)

    private func several(_ paths: [String]) -> RestoreSelection? {
        RestoreSelection(snapshotID: Self.id, paths: paths)
    }

    @Test func severalItemsShareTheDeepestFolderHoldingThemAll() throws {
        let selection = try #require(several(["/a/b/x", "/a/c/y"]))
        #expect(selection.paths == ["/a/b/x", "/a/c/y"])
        #expect(selection.path == nil)
        #expect(selection.sharedFolder == "/a")
        #expect(selection.includePatterns == ["/b/x", "/c/y"])
        let siblings = try #require(several(["/a/b/x", "/a/b/y*"]))
        #expect(siblings.sharedFolder == "/a/b")
        #expect(siblings.includePatterns == ["/x", #"/y\*"#])
        let top = try #require(several(["/Users/k", "/Volumes/P"]))
        #expect(top.sharedFolder == "/")
        #expect(top.includePatterns == ["/Users/k", "/Volumes/P"])
        // `/a/bc` is not inside `/a/b`.
        #expect(try #require(several(["/a/b/x", "/a/bc/y"])).sharedFolder == "/a")
    }

    @Test func oneItemIsAsBeforeAndNoneIsEverything() throws {
        let one = try #require(several(["/Users/k/Documents/FabFilter"]))
        #expect(one == RestoreSelection(snapshotID: Self.id, path: "/Users/k/Documents/FabFilter"))
        #expect(one.path == "/Users/k/Documents/FabFilter")
        #expect(one.sharedFolder == "/Users/k/Documents")
        #expect(one.includePatterns == ["/FabFilter"])
        let everything = try #require(several([]))
        #expect(everything == RestoreSelection(snapshotID: Self.id, path: nil))
        #expect(everything.paths.isEmpty && everything.sharedFolder == nil && everything.includePatterns.isEmpty)
    }

    @Test func itemsThatRepeatOrSitInsideOneAnotherAreRefused() {
        #expect(several(["/a/x", "/a/x"]) == nil)
        #expect(several(["/a/x", "/a/x/y"]) == nil)
        #expect(several(["/a/x/y", "/a/x"]) == nil)
        #expect(several(["/a/x", "relative"]) == nil)
        #expect(several(["/a/x", "/"]) == nil)
        // A name that merely starts the same is another item.
        #expect(several(["/a/x", "/a/xy"]) != nil)
    }

    @Test func moreThanOneCommandCarriesIsRefused() {
        let atLimit = (0..<RestoreSelection.itemLimit).map { "/a/f\($0)" }
        #expect(several(atLimit) != nil)
        #expect(several(atLimit + ["/a/more"]) == nil)
        let long = String(repeating: "n", count: 250)
        let heavy = (0..<(RestoreSelection.patternByteLimit / 250 + 2)).map { "/a/\($0)\(long)" }
        #expect(heavy.count <= RestoreSelection.itemLimit)
        #expect(several(heavy) == nil)
    }

    /// The check says why it refused, so the window can say what is true rather than blame the number of items.
    @Test func aRefusalSaysWhy() {
        func refusal(_ paths: [String], id: String = RestoreSelectionTests.id) -> RestoreSelection.Refusal? {
            if case .failure(let refusal) = RestoreSelection.checked(snapshotID: id, paths: paths) { refusal } else { nil }
        }
        #expect(refusal(["/a"], id: "latest") == .notASnapshotID)
        #expect(refusal((0...RestoreSelection.itemLimit).map { "/a/f\($0)" }) == .tooManyItems)
        #expect(refusal(["/a/../b"]) == .notAPath)
        #expect(refusal(["/"]) == .notAPath)
        #expect(refusal(["/a/bad\nfolder/x.txt"]) == .unsafeCharacter)
        #expect(refusal(["/a/x", "/a/x/y"]) == .inside)
        let long = String(repeating: "n", count: 250)
        #expect(refusal((0..<(RestoreSelection.patternByteLimit / 250 + 2)).map { "/a/\($0)\(long)" }) == .patternsTooLong)
        #expect(refusal(["/a/x", "/a/y"]) == nil)
        #expect((try? RestoreSelection.checked(snapshotID: Self.id, paths: ["/a/x"]).get()) == RestoreSelection(snapshotID: Self.id, path: "/a/x"))
    }

    @Test func severalItemsRoundTripAndOneItemKeepsItsOldShape() throws {
        let selection = try #require(several(["/a/b/x", "/a/c/y"]))
        let data = try JSONEncoder().encode(selection)
        #expect(try JSONDecoder().decode(RestoreSelection.self, from: data) == selection)
        let one = try JSONSerialization.jsonObject(with: JSONEncoder().encode(try #require(several(["/a/b"])))) as? [String: Any]
        #expect(one?["path"] as? String == "/a/b" && one?["paths"] == nil)
        let repeated = Data(#"{"snapshotID":"\#(Self.id)","paths":["/a","/a"]}"#.utf8)
        #expect(throws: (any Error).self) { try JSONDecoder().decode(RestoreSelection.self, from: repeated) }
    }

    @Test func whatHistoryKeepsIsASummary() throws {
        let paths = (0..<8).map { "/a/b/file\($0)" }
        let items = try #require(several(paths)).items
        #expect(items == RestoreItems(
            snapshotID: Self.id, sharedFolder: "/a/b", count: 8, names: ["file0", "file1", "file2", "file3", "file4"]))
        #expect(try #require(several([])).items == RestoreItems(snapshotID: Self.id, sharedFolder: nil, count: 0, names: []))
        #expect(try #require(several(["/a/b/x"])).items == RestoreItems(snapshotID: Self.id, sharedFolder: "/a/b", count: 1, names: ["x"]))
    }

    /// History written by the first build that restored (one `path` beside `type`) still reads.
    @Test func aRecordFromBeforeSeveralItemsStillDecodes() throws {
        let old = Data(#"{"type":"restore","snapshotID":"\#(Self.id)","path":"/a/b/x"}"#.utf8)
        #expect(try JSONDecoder().decode(ResticOperation.self, from: old)
            == .restore(RestoreItems(snapshotID: Self.id, sharedFolder: "/a/b", count: 1, names: ["x"])))
        let everything = Data(#"{"type":"restore","snapshotID":"\#(Self.id)"}"#.utf8)
        #expect(try JSONDecoder().decode(ResticOperation.self, from: everything)
            == .restore(RestoreItems(snapshotID: Self.id, sharedFolder: nil, count: 0, names: [])))
        let now = ResticOperation.restore(RestoreItems(snapshotID: Self.id, sharedFolder: "/a", count: 3, names: ["x", "y", "z"]))
        #expect(try JSONDecoder().decode(ResticOperation.self, from: JSONEncoder().encode(now)) == now)
    }
}
