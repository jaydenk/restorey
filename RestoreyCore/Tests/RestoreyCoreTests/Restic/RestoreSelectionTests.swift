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
            #expect(selection.subfolder == nil)
            #expect(selection.includePattern == nil)
        }
    }

    @Test func anItemIsItsParentAndAPatternForItsName() throws {
        let nested = try #require(RestoreSelection(snapshotID: Self.id, path: "/Users/k/Documents/FabFilter"))
        #expect(nested.itemName == "FabFilter")
        #expect(nested.subfolder == "/Users/k/Documents")
        #expect(nested.includePattern == "/FabFilter")
        let top = try #require(RestoreSelection(snapshotID: Self.id, path: "/Volumes"))
        #expect(top.subfolder == "/")
        #expect(top.includePattern == "/Volumes")
    }

    @Test func patternCharactersInTheNameAreEscaped() throws {
        let selection = try #require(RestoreSelection(snapshotID: Self.id, path: #"/a/we[i]rd *?\ name é"#))
        #expect(selection.includePattern == #"/we\[i]rd \*\?\\ name é"#)
        #expect(selection.itemName == #"we[i]rd *?\ name é"#)
    }

    @Test func itRoundTripsAndDecodingChecksItAgain() throws {
        let selection = try #require(RestoreSelection(snapshotID: Self.id, path: "/a/b"))
        let data = try JSONEncoder().encode(selection)
        #expect(try JSONDecoder().decode(RestoreSelection.self, from: data) == selection)
        let bad = Data(#"{"snapshotID":"latest","path":"/a"}"#.utf8)
        #expect(throws: (any Error).self) { try JSONDecoder().decode(RestoreSelection.self, from: bad) }
    }

    @Test func theOperationRoundTrips() throws {
        let selection = try #require(RestoreSelection(snapshotID: Self.id, path: "/a/b"))
        let op = ResticOperation.restore(selection)
        let data = try JSONEncoder().encode(op)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["type"] as? String == "restore")
        #expect(object["snapshotID"] as? String == Self.id)
        #expect(object["path"] as? String == "/a/b")
        #expect(try JSONDecoder().decode(ResticOperation.self, from: data) == op)
        #expect(op.logSlug == "restore")
        let everything = ResticOperation.restore(try #require(RestoreSelection(snapshotID: Self.id, path: nil)))
        #expect(try JSONDecoder().decode(ResticOperation.self, from: JSONEncoder().encode(everything)) == everything)
    }
}
