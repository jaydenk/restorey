import Foundation
import Testing
@testable import RestoreyCore

/// One line of `restic ls --json` read into an index entry (design of 8 Dec 2026). The fixture is restic 0.20.0's own
/// output for a small backup, with this Mac's names taken out.
struct LsNodeTests {
    private func entry(_ line: String) -> IndexEntry? {
        LsNode.entry(fromLine: Array(line.utf8)[...])
    }

    @Test func theFixturesNodesAreReadAndItsSnapshotLineIsNot() throws {
        let lines = try Fixtures.lines("ls.ndjson")
        #expect(entry(lines[0]) == nil)
        let entries = lines.dropFirst().compactMap(entry)
        #expect(entries.map(\.name) == ["fixture", "src", "d", "empty", "link", "new\nline", "one.txt", "sub", "café.txt", "tab\tname"])
        #expect(entries.map(\.depth) == [1, 2, 3, 4, 4, 4, 4, 4, 5, 4])
        #expect(entries.map(\.kind) == [.folder, .folder, .folder, .folder, .link, .file, .file, .folder, .file, .file])
        #expect(entries.map(\.size) == [0, 0, 0, 0, 0, 1, 5, 0, 1, 1])
        // 09:30:15 on 1 Dec 2026 at +10:30 is 23:00:15 UTC the day before.
        let one = try #require(entries.first { $0.name == "one.txt" })
        #expect(one.modified == Date(timeIntervalSince1970: 1_796_079_615))
    }

    @Test func aDateWithFractionsAndANegativeOffsetIsReadToTheSecond() throws {
        let line = #"{"name":"a","type":"file","path":"/a","size":7,"mtime":"2026-03-01T00:00:01.999999999-05:00","message_type":"node","struct_type":"node"}"#
        #expect(entry(line) == IndexEntry(depth: 1, kind: .file, size: 7, modified: Date(timeIntervalSince1970: 1_772_341_201), name: "a"))
        let zulu = #"{"name":"a","type":"dir","path":"/x/a","mtime":"1970-01-01T00:00:00Z","struct_type":"node"}"#
        #expect(entry(zulu) == IndexEntry(depth: 2, kind: .folder, size: 0, modified: Date(timeIntervalSince1970: 0), name: "a"))
    }

    @Test func escapesInANameAreUndone() {
        let line = #"{"name":"q\"b\\sé😀\/","type":"file","path":"/p/x","size":1,"mtime":"2026-01-01T00:00:00Z","struct_type":"node"}"#
        #expect(entry(line)?.name == "q\"b\\sé😀/")
    }

    @Test func otherKindsAndFieldOrdersAreRead() {
        let fifo = #"{"struct_type":"node","mtime":"2026-01-01T00:00:00Z","extra":{"name":"no","n":[1,{"type":"x"}]},"path":"/a/b/c","type":"fifo","name":"pipe"}"#
        #expect(entry(fifo) == IndexEntry(depth: 3, kind: .other, size: 0, modified: Date(timeIntervalSince1970: 1_767_225_600), name: "pipe"))
    }

    @Test(arguments: [
        "", "[]", "not json", #"{"name":"a","type":"file""#, #"{"message_type":"snapshot","struct_type":"snapshot","paths":["/a"]}"#,
        #"{"name":"a","type":"file","struct_type":"node"}"#, #"{"type":"file","path":"/a","struct_type":"node"}"#,
    ])
    func anythingThatIsNotAWholeNodeIsNil(_ line: String) {
        #expect(entry(line) == nil)
    }
}
