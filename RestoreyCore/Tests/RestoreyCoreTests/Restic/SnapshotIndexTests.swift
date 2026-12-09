import CryptoKit
import Foundation
import Testing
@testable import RestoreyCore

/// The compact, compressed and encrypted listing of one backup (design of 8 Dec 2026): whole or absent, never another
/// backup's or another plan's, and unreadable without the plan's key.
///
/// One at a time: five of these compress and seal megabytes, and Swift Testing starts a suite's tests together. On
/// CI's 3 to 4 cores they held every thread the tests share for about ten seconds (PR 14's log, 10 Dec 2026), so a
/// test with a deadline started beside them (`NetworkQualityTests.aRunPastTheBoundTimesOutAndIsKilled`, 8 s) ran out.
@Suite(.serialized)
struct SnapshotIndexTests {
    private static let id = String(repeating: "ab", count: 32)
    private static let other = String(repeating: "cd", count: 32)
    private static let plan = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
    private static let key = SymmetricKey(size: .bits256)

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

    /// Names that don't compress, so the compressed stream passes 3 MiB and the file holds several chunks.
    private static func incompressible(count: Int) -> [IndexEntry] {
        var generator = SystemRandomNumberGenerator()
        return (0..<count).map { index in
            // Printable ASCII at random: over six bits in every byte, which lzfse can't take away.
            let name = String((0..<255).map { _ in Character(Unicode.Scalar(UInt8.random(in: 0x20...0x7E, using: &generator))) })
            return IndexEntry(
                depth: 1, kind: .file, size: Int64(index), modified: Date(timeIntervalSince1970: Double(index)), name: name)
        }
    }

    private func write(
        _ entries: [IndexEntry], to directory: URL, id: String = SnapshotIndexTests.id, plan: UUID = SnapshotIndexTests.plan,
        key: SymmetricKey = SnapshotIndexTests.key, name: String? = nil
    ) throws -> URL {
        let final = directory.appendingPathComponent(name ?? "\(id).listing", isDirectory: false)
        let writer = try SnapshotIndexWriter(snapshotID: id, planID: plan, key: key, partial: final.appendingPathExtension("partial"))
        for entry in entries { try writer.append(entry) }
        #expect(try writer.finish(renamingTo: final) == entries.count)
        return final
    }

    private func read(_ url: URL, id: String = SnapshotIndexTests.id, plan: UUID = SnapshotIndexTests.plan,
                      key: SymmetricKey = SnapshotIndexTests.key) throws(SnapshotIndexError) -> [IndexEntry] {
        try SnapshotIndex.read(url, key: key, planID: plan, expecting: id)
    }

    /// The chunks after the header, each ciphertext and tag, as the reader splits them.
    private func chunks(_ data: Data) -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        var offset = SnapshotIndex.headerSize
        let whole = SnapshotIndex.chunkSize + SnapshotIndex.tagSize
        while data.count - offset > whole {
            ranges.append(offset..<offset + whole)
            offset += whole
        }
        ranges.append(offset..<data.count)
        return ranges
    }

    @Test func whatIsWrittenIsReadBack() throws {
        let directory = try scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = try write(Self.entries, to: directory)
        #expect(try read(file) == Self.entries)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["\(Self.id).listing"])
        let mode = try #require(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber)
        #expect(mode.intValue == 0o600)
        // Encrypted: no name is in the file as written, and neither is the inner stream's magic.
        let raw = try Data(contentsOf: file)
        #expect(raw.range(of: Data("Users".utf8)) == nil)
        #expect(raw.range(of: Data("RLST".utf8)) == nil)
    }

    /// What the agent hands the app: the compressed stream, which parses without the key.
    @Test func theDecryptedContentsParseToTheSameEntries() throws {
        let directory = try scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = try write(Self.entries, to: directory)
        let compressed = try SnapshotIndex.decrypt(file, key: Self.key, planID: Self.plan, expecting: Self.id)
        let packed = try SnapshotIndex.parse(compressed: compressed, expecting: Self.id)
        #expect((0..<packed.count).map { packed.entry($0) } == Self.entries)
        #expect(throws: SnapshotIndexError.wrongSnapshot) { try SnapshotIndex.parse(compressed: compressed, expecting: Self.other) }
        #expect(throws: SnapshotIndexError.unreadable) { try SnapshotIndex.parse(compressed: Data(), expecting: Self.id) }
    }

    @Test func anEmptyBackupAndALargeOneRoundTrip() throws {
        let directory = try scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let empty = try write([], to: directory)
        #expect(try read(empty).isEmpty)
        #expect(chunks(try Data(contentsOf: empty)).count == 1, "an empty listing still has its one, last chunk")
        // Past the writer's buffer several times over.
        let many = (0..<200_000).map {
            IndexEntry(depth: UInt16($0 % 9 + 1), kind: .file, size: Int64($0), modified: Date(timeIntervalSince1970: Double($0)), name: "file-\($0).txt")
        }
        let file = try write(many, to: directory, id: Self.other)
        #expect(try read(file, id: Self.other) == many)
        // Compressed: well under the 30-odd bytes an entry takes as written.
        let size = try #require(try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)
        #expect(size.intValue < many.count * 12)
    }

    @Test func aListingOfSeveralChunksRoundTrips() throws {
        let directory = try scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let many = Self.incompressible(count: 16_000)
        let file = try write(many, to: directory)
        let raw = try Data(contentsOf: file)
        #expect(raw.count > 3 * SnapshotIndex.chunkSize)
        #expect(chunks(raw).count >= 4)
        #expect(try read(file) == many)
    }

    @Test func theWrongKeyOpensNothing() throws {
        let directory = try scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = try write(Self.entries, to: directory)
        #expect(throws: SnapshotIndexError.unauthentic) { try read(file, key: SymmetricKey(size: .bits256)) }
    }

    @Test func anotherBackupsOrAnotherPlansFileIsRefused() throws {
        let directory = try scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = try write(Self.entries, to: directory)
        #expect(throws: SnapshotIndexError.wrongSnapshot) { try read(file, id: Self.other) }
        #expect(throws: SnapshotIndexError.unauthentic) { try read(file, plan: UUID()) }

        // Another backup's file, its clear header rewritten to name this backup: the header is authenticated.
        var forged = try Data(contentsOf: try write(Self.entries, to: directory, id: Self.other))
        forged.replaceSubrange(8..<72, with: Data(Self.id.utf8))
        let moved = directory.appendingPathComponent("moved", isDirectory: false)
        try forged.write(to: moved)
        #expect(throws: SnapshotIndexError.unauthentic) { try read(moved) }
    }

    @Test func oneChangedByteAnywhereIsRefused() throws {
        let directory = try scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let whole = try Data(contentsOf: try write(Self.incompressible(count: 6_000), to: directory))
        let ranges = chunks(whole)
        #expect(ranges.count >= 2)
        let damaged = directory.appendingPathComponent("damaged", isDirectory: false)
        let places = [
            0, 5, 20, SnapshotIndex.headerSize - 1,  // magic, version, snapshot ID, random part of the header
            ranges[0].lowerBound + 100,  // inside a chunk's ciphertext
            ranges[0].upperBound - 1,  // inside its tag
            ranges[ranges.count - 1].upperBound - 1,  // the last chunk's tag
        ]
        for place in places {
            var data = whole
            data[place] ^= 0x01
            try data.write(to: damaged)
            #expect(throws: SnapshotIndexError.self, "byte \(place)") { try read(damaged) }
        }
    }

    @Test func aFileCutShortAnywhereIsRefused() throws {
        let directory = try scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let whole = try Data(contentsOf: try write(Self.incompressible(count: 6_000), to: directory))
        let ranges = chunks(whole)
        let damaged = directory.appendingPathComponent("damaged", isDirectory: false)
        // At a chunk boundary (a whole file of fewer chunks, the last one not marked last), mid-chunk, mid-header.
        for count in [0, 1, SnapshotIndex.headerSize, ranges[0].upperBound, ranges[0].upperBound + 17, whole.count - 1] {
            try whole.prefix(count).write(to: damaged)
            #expect(throws: SnapshotIndexError.self, "cut at \(count)") { try read(damaged) }
        }
        try Data("not an index at all, just some text".utf8).write(to: damaged)
        #expect(throws: SnapshotIndexError.unreadable) { try read(damaged) }
        #expect(throws: SnapshotIndexError.unreadable) { try read(directory.appendingPathComponent("missing", isDirectory: false)) }
    }

    @Test func chunksInAnotherOrderAreRefused() throws {
        let directory = try scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let whole = try Data(contentsOf: try write(Self.incompressible(count: 10_000), to: directory))
        let ranges = chunks(whole)
        #expect(ranges.count >= 3)
        var swapped = whole.prefix(SnapshotIndex.headerSize)
        swapped += whole[ranges[1]]
        swapped += whole[ranges[0]]
        for range in ranges.dropFirst(2) { swapped += whole[range] }
        #expect(swapped.count == whole.count)
        let damaged = directory.appendingPathComponent("swapped", isDirectory: false)
        try swapped.write(to: damaged)
        #expect(throws: SnapshotIndexError.unauthentic) { try read(damaged) }
    }

    /// Two files under one key never share a nonce: each has its own random part.
    @Test func twoFilesUnderOneKeyDifferInTheirRandomPart() throws {
        let directory = try scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = try Data(contentsOf: try write(Self.entries, to: directory, name: "one"))
        let second = try Data(contentsOf: try write(Self.entries, to: directory, name: "two"))
        let random = 72..<SnapshotIndex.headerSize
        #expect(first[random] != second[random])
        #expect(first.suffix(from: SnapshotIndex.headerSize) != second.suffix(from: SnapshotIndex.headerSize))
    }

    /// A listing restic never finished (it was stopped, or failed) has no end mark: it is never taken for a whole one.
    @Test func aListingWithoutItsEndIsTruncated() throws {
        let directory = try scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let partial = directory.appendingPathComponent("x.partial", isDirectory: false)
        let writer = try SnapshotIndexWriter(snapshotID: Self.id, planID: Self.plan, key: Self.key, partial: partial)
        for entry in Self.entries { try writer.append(entry) }
        try writer.flushForTesting()
        #expect(throws: SnapshotIndexError.truncated) { try read(partial) }
        writer.abandon()
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    @Test func aLaterFormatIsRefusedAsThat() throws {
        let directory = try scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let final = directory.appendingPathComponent("v.listing", isDirectory: false)
        let writer = try SnapshotIndexWriter(
            snapshotID: Self.id, planID: Self.plan, key: Self.key, partial: final.appendingPathExtension("partial"),
            formatVersion: SnapshotIndex.formatVersion + 1)
        _ = try writer.finish(renamingTo: final)
        #expect(throws: SnapshotIndexError.wrongVersion) { try read(final) }
    }

    /// A listing from before encryption (an lzfse stream of version 1) is not a listing now: it is read again.
    @Test func aListingWrittenBeforeEncryptionIsRefused() throws {
        let directory = try scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        var plain = Data("RLST".utf8)
        withUnsafeBytes(of: UInt32(1).littleEndian) { plain.append(contentsOf: $0) }
        plain += Data(Self.id.utf8)
        withUnsafeBytes(of: UInt16(0).littleEndian) { plain.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt64(0).littleEndian) { plain.append(contentsOf: $0) }
        let old = directory.appendingPathComponent("old.listing", isDirectory: false)
        try ((plain as NSData).compressed(using: .lzfse) as Data).write(to: old)
        #expect(throws: SnapshotIndexError.unreadable) { try read(old) }
    }

    @Test func aKeyIsKeptAsTextAndReadBack() throws {
        let key = SnapshotIndex.makeKey()
        #expect(key.bitCount == 256)
        let text = SnapshotIndex.text(of: key)
        let back = try #require(SnapshotIndex.key(fromText: text))
        #expect(Self.bytes(back) == Self.bytes(key))
        #expect(SnapshotIndex.key(fromText: "not base64") == nil)
        #expect(SnapshotIndex.key(fromText: Data(repeating: 1, count: 16).base64EncodedString()) == nil)
        #expect(Self.bytes(SnapshotIndex.makeKey()) != Self.bytes(key))
    }

    private static func bytes(_ key: SymmetricKey) -> Data { key.withUnsafeBytes { Data($0) } }

    @Test func theFilesPlaceIsByPlanAndSnapshot() {
        let url = SnapshotIndex.url(caches: URL(fileURLWithPath: "/c", isDirectory: true), planID: Self.plan, snapshotID: Self.id)
        #expect(url.path == "/c/listings/11111111-2222-3333-4444-555555555555/\(Self.id).listing")
    }
}
