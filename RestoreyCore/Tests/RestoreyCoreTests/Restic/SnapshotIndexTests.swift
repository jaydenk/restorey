import Foundation
import Testing
@testable import RestoreyCore

/// The compact, compressed listing of one backup (design of 8 Dec 2026): whole or absent, and never another backup's.
struct SnapshotIndexTests {
    private static let id = String(repeating: "ab", count: 32)
    private static let other = String(repeating: "cd", count: 32)

    private func scratch() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("restorey-index-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private static let entries: [IndexEntry] = [
        IndexEntry(depth: 1, kind: .folder, size: 0, modified: Date(timeIntervalSince1970: 1_796_079_615), name: "Users"),
        IndexEntry(depth: 2, kind: .folder, size: 0, modified: Date(timeIntervalSince1970: -5), name: "empty"),
        IndexEntry(depth: 2, kind: .file, size: 5_000_000_000, modified: Date(timeIntervalSince1970: 1), name: "tab\tname"),
        IndexEntry(depth: 2, kind: .link, size: 0, modified: Date(timeIntervalSince1970: 2), name: "new\nline"),
        IndexEntry(depth: 2, kind: .other, size: 0, modified: Date(timeIntervalSince1970: 3), name: String(repeating: "é", count: 127)),
        IndexEntry(depth: 2, kind: .file, size: 1, modified: Date(timeIntervalSince1970: 4), name: ""),
    ]

    private func write(_ entries: [IndexEntry], to directory: URL, id: String = SnapshotIndexTests.id) throws -> URL {
        let final = directory.appendingPathComponent("\(id).listing", isDirectory: false)
        let writer = try SnapshotIndexWriter(snapshotID: id, partial: final.appendingPathExtension("partial"))
        for entry in entries { try writer.append(entry) }
        #expect(try writer.finish(renamingTo: final) == entries.count)
        return final
    }

    @Test func whatIsWrittenIsReadBack() throws {
        let directory = try scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = try write(Self.entries, to: directory)
        #expect(try SnapshotIndex.read(file, expecting: Self.id) == Self.entries)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["\(Self.id).listing"])
        let mode = try #require(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber)
        #expect(mode.intValue == 0o600)
    }

    @Test func anEmptyBackupAndALargeOneRoundTrip() throws {
        let directory = try scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(try SnapshotIndex.read(try write([], to: directory), expecting: Self.id).isEmpty)
        // Past the writer's buffer several times over.
        let many = (0..<200_000).map {
            IndexEntry(depth: UInt16($0 % 9 + 1), kind: .file, size: Int64($0), modified: Date(timeIntervalSince1970: Double($0)), name: "file-\($0).txt")
        }
        let file = try write(many, to: directory, id: Self.other)
        #expect(try SnapshotIndex.read(file, expecting: Self.other) == many)
        // Compressed: well under the 30-odd bytes an entry takes as written.
        let size = try #require(try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)
        #expect(size.intValue < many.count * 12)
    }

    @Test func anotherBackupsFileIsRefused() throws {
        let directory = try scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = try write(Self.entries, to: directory)
        #expect(throws: SnapshotIndexError.wrongSnapshot) { try SnapshotIndex.read(file, expecting: Self.other) }
    }

    @Test func aFileCutShortOrDamagedIsRefused() throws {
        let directory = try scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let whole = try Data(contentsOf: try write(Self.entries, to: directory))
        let damaged = directory.appendingPathComponent("damaged", isDirectory: false)
        for count in [0, 1, whole.count / 2, whole.count - 1] {
            try whole.prefix(count).write(to: damaged)
            #expect(throws: SnapshotIndexError.self) { try SnapshotIndex.read(damaged, expecting: Self.id) }
        }
        try Data("not an index at all, just some text".utf8).write(to: damaged)
        #expect(throws: SnapshotIndexError.self) { try SnapshotIndex.read(damaged, expecting: Self.id) }
        #expect(throws: SnapshotIndexError.unreadable) {
            try SnapshotIndex.read(directory.appendingPathComponent("missing", isDirectory: false), expecting: Self.id)
        }
    }

    /// A listing restic never finished (it was stopped, or failed) has no end mark: it is never taken for a whole one.
    @Test func aListingWithoutItsEndIsTruncated() throws {
        let directory = try scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let partial = directory.appendingPathComponent("x.partial", isDirectory: false)
        let writer = try SnapshotIndexWriter(snapshotID: Self.id, partial: partial)
        for entry in Self.entries { try writer.append(entry) }
        try writer.flushForTesting()
        #expect(throws: SnapshotIndexError.truncated) { try SnapshotIndex.read(partial, expecting: Self.id) }
        writer.abandon()
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    @Test func aLaterFormatIsRefusedAsThat() throws {
        let directory = try scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let final = directory.appendingPathComponent("v.listing", isDirectory: false)
        let writer = try SnapshotIndexWriter(
            snapshotID: Self.id, partial: final.appendingPathExtension("partial"), formatVersion: SnapshotIndex.formatVersion + 1)
        _ = try writer.finish(renamingTo: final)
        #expect(throws: SnapshotIndexError.wrongVersion) { try SnapshotIndex.read(final, expecting: Self.id) }
    }

    @Test func theFilesPlaceIsByPlanAndSnapshot() {
        let plan = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
        let url = SnapshotIndex.url(caches: URL(fileURLWithPath: "/c", isDirectory: true), planID: plan, snapshotID: Self.id)
        #expect(url.path == "/c/listings/11111111-2222-3333-4444-555555555555/\(Self.id).listing")
    }
}
