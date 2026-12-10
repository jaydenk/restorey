import CryptoKit
import Foundation
import Testing
@testable import AgentCore
import RestoreyCore

/// The backup listings kept on disk (design of 8 Dec 2026): which stay, which go, and how much they take.
struct IndexStoreTests {
    private func scratch() throws -> URL {
        let caches = FileManager.default.temporaryDirectory.appendingPathComponent("restorey-store-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: caches, withIntermediateDirectories: true)
        return caches
    }

    private static func id(_ character: Character) -> String { String(repeating: character, count: 64) }

    @discardableResult
    private func listing(_ caches: URL, _ plan: UUID, _ character: Character, bytes: Int = 100, usedSecondsAgo: TimeInterval = 0) throws -> URL {
        let url = SnapshotIndex.url(caches: caches, planID: plan, snapshotID: Self.id(character))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 7, count: bytes).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-usedSecondsAgo)], ofItemAtPath: url.path)
        return url
    }

    private func names(_ caches: URL, _ plan: UUID) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: SnapshotIndex.directory(caches: caches, planID: plan).path)) ?? []).sorted()
    }

    @Test func pruningRemovesListingsOfBackupsNoLongerListedAndUnfinishedOnes() throws {
        let caches = try scratch()
        defer { try? FileManager.default.removeItem(at: caches) }
        let plan = UUID()
        try listing(caches, plan, "a")
        try listing(caches, plan, "b")
        let partial = SnapshotIndex.url(caches: caches, planID: plan, snapshotID: Self.id("c")).appendingPathExtension("partial")
        try Data("x".utf8).write(to: partial)
        let other = UUID()
        try listing(caches, other, "z")

        let removed = IndexStore.prune(caches: caches, planID: plan, keeping: [Self.id("b")], limitBytes: .max)

        #expect(removed == 2)
        #expect(names(caches, plan) == ["\(Self.id("b")).listing"])
        #expect(names(caches, other) == ["\(Self.id("z")).listing"])
    }

    /// After a list of backups a read may be writing its unfinished file at that moment: that prune leaves unfinished
    /// files alone, even past the limit.
    @Test func pruningWithoutUnfinishedLeavesAFileBeingWritten() throws {
        let caches = try scratch()
        defer { try? FileManager.default.removeItem(at: caches) }
        let plan = UUID()
        try listing(caches, plan, "a")
        let partial = SnapshotIndex.url(caches: caches, planID: plan, snapshotID: Self.id("c")).appendingPathExtension("partial")
        try Data(repeating: 1, count: 400).write(to: partial)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-900)], ofItemAtPath: partial.path)

        let removed = IndexStore.prune(caches: caches, planID: plan, keeping: [], limitBytes: 10, unfinished: false)

        #expect(removed == 1)
        #expect(names(caches, plan) == ["\(Self.id("c")).listing.partial"])
    }

    /// A listing that can't be put in place leaves no unfinished file behind.
    @Test func aSinkThatCannotFinishRemovesItsUnfinishedFile() throws {
        let caches = try scratch()
        defer { try? FileManager.default.removeItem(at: caches) }
        let partial = caches.appendingPathComponent("x.listing.partial")
        let sink = IndexSink(
            writer: try SnapshotIndexWriter(snapshotID: Self.id("a"), planID: UUID(), key: SnapshotIndex.makeKey(), partial: partial)) { _ in }
        #expect(!sink.finish(renamingTo: caches.appendingPathComponent("missing/x.listing")))
        #expect(!FileManager.default.fileExists(atPath: partial.path))
    }

    /// The tree is built from each entry's depth, so a node line dropped would file every later entry at its depth under
    /// the wrong folder while the listing still opened as whole. A node that can't be read fails the read; restic's
    /// snapshot line, printed first, and blank lines are skipped (final review, re-graded Important).
    @Test func aNodeLineThatCannotBeReadFailsTheReadAndTheSnapshotLineAndBlankLinesDoNot() throws {
        let caches = try scratch()
        defer { try? FileManager.default.removeItem(at: caches) }
        // As restic 0.20.0 prints them (RestoreyCoreTests' ls.ndjson): the snapshot line, then a node per entry.
        let lines = [
            #"{"time":"2026-12-08T14:05:57+10:30","paths":["/a"],"hostname":"h","id":"\#(Self.id("a"))","message_type":"snapshot","struct_type":"snapshot"}"#,
            #"{"name":"a","type":"dir","path":"/a","mtime":"2026-01-01T00:00:00Z","message_type":"node","struct_type":"node"}"#,
            #"{"name":"b","type":"dir","path":"/a/b","mtime":"2026-01-01T00:00:00Z","message_type":"node","struct_type":"node"}"#,
            #"{"name":"c.txt","type":"file","path":"/a/b/c.txt","size":3,"mtime":"2026-01-01T00:00:00Z","message_type":"node","struct_type":"node"}"#,
            #"{"name":"d.txt","type":"file","path":"/a/d.txt","size":1,"mtime":"2026-01-01T00:00:00Z","message_type":"node","struct_type":"node"}"#,
        ]
        func sink(_ name: String) throws -> IndexSink {
            try IndexSink(writer: SnapshotIndexWriter(
                snapshotID: Self.id("a"), planID: UUID(), key: SnapshotIndex.makeKey(),
                partial: caches.appendingPathComponent("\(name).listing.partial"))) { _ in }
        }
        func feed(_ sink: IndexSink, _ lines: [String]) {
            for line in lines { sink.consume(Array(line.utf8)[...]) }
        }

        let whole = try sink("whole")
        feed(whole, [""] + lines.prefix(1) + [""] + lines.dropFirst() + ["", " "])
        #expect(!whole.failed)
        #expect(whole.finish(renamingTo: caches.appendingPathComponent("whole.listing")))

        let node = lines[3]
        let broken = try sink("broken")
        feed(broken, Array(lines.prefix(3)) + [String(node.prefix(node.count / 2))] + lines.dropFirst(4))
        #expect(broken.failed)

        let notNode = try sink("not-node")
        feed(notNode, Array(lines.prefix(3)) + [#"{"message_type":"summary"}"#] + lines.dropFirst(3))
        #expect(notNode.failed)

        // The snapshot line comes first: a second one among the nodes isn't restic's output.
        let late = try sink("late")
        feed(late, Array(lines) + lines.prefix(1))
        #expect(late.failed)
    }

    /// Opening a listing is decrypting it with the plan's key: what doesn't open (another key, none, damage) is
    /// removed, so it is read again rather than shown.
    @Test func openingAListingDecryptsItAndRemovesOneThatDoesNotOpen() throws {
        let caches = try scratch()
        defer { try? FileManager.default.removeItem(at: caches) }
        let plan = UUID(), key = SnapshotIndex.makeKey()
        let url = SnapshotIndex.url(caches: caches, planID: plan, snapshotID: Self.id("a"))
        let writer = try SnapshotIndexWriter(snapshotID: Self.id("a"), planID: plan, key: key, partial: url.appendingPathExtension("partial"))
        try writer.append(IndexEntry(depth: 1, kind: .file, size: 1, modified: Date(timeIntervalSince1970: 0), name: "a"))
        _ = try writer.finish(renamingTo: url)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -5000)], ofItemAtPath: url.path)

        let opened = try #require(IndexStore.open(caches: caches, planID: plan, snapshotID: Self.id("a"), key: key))
        #expect(try SnapshotIndex.parse(compressed: opened, expecting: Self.id("a")).count == 1)
        let used = try #require(try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date)
        #expect(abs(used.timeIntervalSinceNow) < 60)
        #expect(IndexStore.open(caches: caches, planID: plan, snapshotID: Self.id("b"), key: key) == nil)

        #expect(IndexStore.open(caches: caches, planID: plan, snapshotID: Self.id("a"), key: SnapshotIndex.makeKey()) == nil)
        #expect(!FileManager.default.fileExists(atPath: url.path))

        try listing(caches, plan, "c")
        #expect(IndexStore.open(caches: caches, planID: plan, snapshotID: Self.id("c"), key: nil) == nil)
        #expect(names(caches, plan).isEmpty)
    }

    @Test func pastTheLimitTheLeastRecentlyUsedGoFirstAcrossPlans() throws {
        let caches = try scratch()
        defer { try? FileManager.default.removeItem(at: caches) }
        let plan = UUID(), other = UUID()
        try listing(caches, plan, "a", bytes: 400, usedSecondsAgo: 300)
        try listing(caches, plan, "b", bytes: 400, usedSecondsAgo: 10)
        try listing(caches, other, "c", bytes: 400, usedSecondsAgo: 200)
        #expect(IndexStore.totalBytes(caches: caches) == 1200)

        let removed = IndexStore.prune(caches: caches, planID: plan, keeping: nil, limitBytes: 500)

        #expect(removed == 2)
        #expect(names(caches, plan) == ["\(Self.id("b")).listing"])
        #expect(names(caches, other).isEmpty)
        #expect(IndexStore.totalBytes(caches: caches) == 400)
    }

    @Test func askingForAListingMarksItUsed() throws {
        let caches = try scratch()
        defer { try? FileManager.default.removeItem(at: caches) }
        let plan = UUID()
        let url = try listing(caches, plan, "a", usedSecondsAgo: 5000)
        #expect(IndexStore.existing(caches: caches, planID: plan, snapshotID: Self.id("a")) == url)
        let used = try #require(try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date)
        #expect(abs(used.timeIntervalSinceNow) < 60)
        #expect(IndexStore.existing(caches: caches, planID: plan, snapshotID: Self.id("b")) == nil)
    }

    @Test func removingAPlansListingsAndClearingAll() throws {
        let caches = try scratch()
        defer { try? FileManager.default.removeItem(at: caches) }
        let plan = UUID(), other = UUID()
        try listing(caches, plan, "a")
        try listing(caches, other, "b")
        IndexStore.remove(caches: caches, planID: plan)
        #expect(names(caches, plan).isEmpty && names(caches, other).count == 1)
        IndexStore.clear(caches: caches)
        #expect(IndexStore.totalBytes(caches: caches) == 0)
        #expect(names(caches, other).isEmpty)
        // Nothing there at all is no error.
        IndexStore.clear(caches: caches)
        #expect(IndexStore.prune(caches: caches, planID: plan, keeping: [], limitBytes: 0) == 0)
    }
}
