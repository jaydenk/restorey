import Compression
import Foundation

public enum SnapshotIndexError: Error, Equatable {
    /// The file isn't there, can't be read, or isn't an index.
    case unreadable
    /// An index in a format this build doesn't know.
    case wrongVersion
    /// A whole index, of another backup.
    case wrongSnapshot
    /// An index that stops before its end: restic never finished the listing it was made from.
    case truncated
}

/// The index of one backup's contents (design of 8 Dec 2026): every entry restic's `ls` gave, kept compactly and
/// compressed, so the Restore Files window can browse and search a backup without asking restic again.
///
/// Inside the lzfse stream: `RLST`, the format version, the snapshot's 64-character ID, then one record per entry
/// (depth, kind, size, modified time in whole seconds, name), and last an end mark with the number of entries.
/// Integers are little-endian. A file without that end mark, or whose count differs, is not a backup's contents.
///
/// The file holds the names of everything backed up: mode 0600, in the user's Caches, and disposable.
public enum SnapshotIndex {
    public static let formatVersion: UInt32 = 1
    static let magic: [UInt8] = Array("RLST".utf8)
    /// A depth no entry has, marking the end. The count follows it.
    static let endMark: UInt16 = 0

    /// `<caches>/listings/<plan>/<snapshot>.listing`: by plan, since the app and the agent both know a plan's ID.
    public static func url(caches: URL, planID: UUID, snapshotID: String) -> URL {
        directory(caches: caches, planID: planID).appendingPathComponent("\(snapshotID).listing", isDirectory: false)
    }

    public static func directory(caches: URL, planID: UUID) -> URL {
        directory(caches: caches).appendingPathComponent(planID.uuidString, isDirectory: true)
    }

    public static func directory(caches: URL) -> URL {
        caches.appendingPathComponent("listings", isDirectory: true)
    }

    /// Every entry of the index at `url`, in restic's order, as values. For tests and small backups: a home folder is
    /// over a million strings, which `readPacked` avoids.
    public static func read(_ url: URL, expecting snapshotID: String) throws(SnapshotIndexError) -> [IndexEntry] {
        let packed = try readPacked(url, expecting: snapshotID)
        return (0..<packed.count).map { packed.entry($0) }
    }

    /// The index at `url` as columns, names in one block. Reads and decompresses the whole file: never call it on
    /// the main actor.
    public static func readPacked(_ url: URL, expecting snapshotID: String) throws(SnapshotIndexError) -> PackedIndex {
        guard let compressed = try? Data(contentsOf: url), !compressed.isEmpty,
            let data = try? (compressed as NSData).decompressed(using: .lzfse) as Data
        else { throw .unreadable }
        return try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) throws(SnapshotIndexError) -> PackedIndex in
            var cursor = Cursor(raw: raw)
            guard let magic = cursor.bytes(4), Array(magic) == Self.magic, let version = cursor.u32() else { throw .unreadable }
            guard version == formatVersion else { throw .wrongVersion }
            guard let id = cursor.bytes(64) else { throw .truncated }
            guard String(decoding: id, as: UTF8.self) == snapshotID else { throw .wrongSnapshot }
            var packed = PackedIndex()
            // About 40 bytes an entry: one allocation each instead of doubling a million times.
            let estimate = raw.count / 40
            packed.reserve(estimate, nameBytes: raw.count / 2)
            while true {
                guard let depth = cursor.u16() else { throw .truncated }
                if depth == endMark {
                    guard let count = cursor.u64(), cursor.atEnd, count == UInt64(packed.count) else { throw .truncated }
                    packed.nameOffsets.append(UInt32(packed.names.count))
                    return packed
                }
                guard let kindByte = cursor.u8(), let size = cursor.u64(), let modified = cursor.u64(), let length = cursor.u16(),
                    let nameBytes = cursor.bytes(Int(length))
                else { throw .truncated }
                guard IndexEntry.Kind(rawValue: kindByte) != nil, packed.names.count + nameBytes.count < Int(UInt32.max) else {
                    throw .unreadable
                }
                packed.depths.append(depth)
                packed.kinds.append(kindByte)
                packed.sizes.append(Int64(bitPattern: size))
                packed.modified.append(Int64(bitPattern: modified))
                packed.nameOffsets.append(UInt32(packed.names.count))
                packed.names.append(contentsOf: nameBytes)
            }
        }
    }

    private struct Cursor {
        let raw: UnsafeRawBufferPointer
        var offset = 0

        var atEnd: Bool { offset == raw.count }

        mutating func bytes(_ count: Int) -> UnsafeRawBufferPointer? {
            guard count >= 0, offset + count <= raw.count else { return nil }
            defer { offset += count }
            return UnsafeRawBufferPointer(rebasing: raw[offset..<offset + count])
        }

        mutating func u8() -> UInt8? { bytes(1)?[0] }
        mutating func u16() -> UInt16? { bytes(2).map { UInt16(littleEndian: $0.loadUnaligned(as: UInt16.self)) } }
        mutating func u32() -> UInt32? { bytes(4).map { UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)) } }
        mutating func u64() -> UInt64? { bytes(8).map { UInt64(littleEndian: $0.loadUnaligned(as: UInt64.self)) } }
    }
}

/// An index's entries as columns, in restic's depth-first order, with every name's bytes in one block: a million
/// entries without a million strings.
public struct PackedIndex: Sendable {
    public internal(set) var depths: [UInt16] = []
    /// `IndexEntry.Kind` raw values.
    public internal(set) var kinds: [UInt8] = []
    public internal(set) var sizes: [Int64] = []
    /// Seconds since 1970.
    public internal(set) var modified: [Int64] = []
    /// Where each name starts in `names`, with one more at the end: entry `i`'s name is `names[offsets[i]..<offsets[i + 1]]`.
    public internal(set) var nameOffsets: [UInt32] = []
    public internal(set) var names: [UInt8] = []

    public var count: Int { depths.count }

    public init() {}

    public init(entries: [IndexEntry]) {
        reserve(entries.count, nameBytes: entries.count * 16)
        for entry in entries {
            depths.append(entry.depth)
            kinds.append(entry.kind.rawValue)
            sizes.append(entry.size)
            modified.append(Int64(entry.modified.timeIntervalSince1970.rounded(.down)))
            nameOffsets.append(UInt32(names.count))
            names.append(contentsOf: entry.name.utf8)
        }
        nameOffsets.append(UInt32(names.count))
    }

    mutating func reserve(_ entries: Int, nameBytes: Int) {
        depths.reserveCapacity(entries)
        kinds.reserveCapacity(entries)
        sizes.reserveCapacity(entries)
        modified.reserveCapacity(entries)
        nameOffsets.reserveCapacity(entries + 1)
        names.reserveCapacity(nameBytes)
    }

    public func nameBytes(_ index: Int) -> ArraySlice<UInt8> {
        names[Int(nameOffsets[index])..<Int(nameOffsets[index + 1])]
    }

    public func name(_ index: Int) -> String {
        String(decoding: nameBytes(index), as: UTF8.self)
    }

    public func entry(_ index: Int) -> IndexEntry {
        IndexEntry(
            depth: depths[index], kind: IndexEntry.Kind(rawValue: kinds[index]) ?? .other, size: sizes[index],
            modified: Date(timeIntervalSince1970: TimeInterval(modified[index])), name: name(index))
    }
}

/// Writes an index as restic's listing streams in, compressing as it goes: the listing is never held in memory.
/// The file is written under a temporary name and takes its real one only in `finish`, once the caller knows restic
/// ended well; `abandon` removes it. Not thread-safe: one writer, one thread at a time.
public final class SnapshotIndexWriter {
    private let partial: URL
    private let handle: FileHandle
    private var stream: compression_stream
    private var pending: [UInt8] = []
    private let output: UnsafeMutablePointer<UInt8>
    private var count = 0
    private var ended = false

    private static let chunk = 1 << 20

    /// `formatVersion` is for tests of a later format.
    public init(snapshotID: String, partial: URL, formatVersion: UInt32 = SnapshotIndex.formatVersion) throws {
        precondition(snapshotID.utf8.count == 64, "a full snapshot ID")
        self.partial = partial
        let fm = FileManager.default
        try fm.createDirectory(
            at: partial.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.removeItem(at: partial)
        guard fm.createFile(atPath: partial.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        handle = try FileHandle(forWritingTo: partial)
        output = .allocate(capacity: Self.chunk)
        stream = compression_stream(dst_ptr: output, dst_size: 0, src_ptr: output, src_size: 0, state: nil)
        guard compression_stream_init(&stream, COMPRESSION_STREAM_ENCODE, COMPRESSION_LZFSE) == COMPRESSION_STATUS_OK else {
            output.deallocate()
            throw CocoaError(.fileWriteUnknown)
        }
        pending.reserveCapacity(Self.chunk + 1024)
        pending += SnapshotIndex.magic
        put(formatVersion)
        pending += Array(snapshotID.utf8)
    }

    deinit {
        if !ended {
            compression_stream_destroy(&stream)
            try? handle.close()
        }
        output.deallocate()
    }

    public func append(_ entry: IndexEntry) throws {
        precondition(entry.depth != SnapshotIndex.endMark, "depth 0 marks the end")
        let name = Array(entry.name.utf8)
        // A name is at most 255 bytes on every file system restic backs up; one that isn't can't be kept.
        guard name.count <= Int(UInt16.max) else { throw CocoaError(.fileWriteInvalidFileName) }
        put(entry.depth)
        pending.append(entry.kind.rawValue)
        put(UInt64(bitPattern: entry.size))
        put(UInt64(bitPattern: Int64(entry.modified.timeIntervalSince1970.rounded(.down))))
        put(UInt16(name.count))
        pending += name
        count += 1
        if pending.count >= Self.chunk { try compress(finalising: false) }
    }

    /// Ends the index and gives the file its name. Returns how many entries it holds. Call only when restic exited 0:
    /// the end mark is what says the listing is whole.
    public func finish(renamingTo final: URL) throws -> Int {
        put(SnapshotIndex.endMark)
        put(UInt64(count))
        try compress(finalising: true)
        try close()
        let fm = FileManager.default
        try? fm.removeItem(at: final)
        try fm.moveItem(at: partial, to: final)
        return count
    }

    /// Stops and removes the unfinished file.
    public func abandon() {
        try? close()
        try? FileManager.default.removeItem(at: partial)
    }

    /// Writes out what has been appended, as if the process had died here: no end mark.
    func flushForTesting() throws {
        try compress(finalising: true)
        try close()
    }

    private func close() throws {
        guard !ended else { return }
        ended = true
        compression_stream_destroy(&stream)
        try handle.close()
    }

    private func put<T: FixedWidthInteger>(_ value: T) {
        withUnsafeBytes(of: value.littleEndian) { pending.append(contentsOf: $0) }
    }

    private func compress(finalising: Bool) throws {
        let flags = finalising ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0
        try pending.withUnsafeBufferPointer { source in
            stream.src_ptr = source.baseAddress ?? UnsafePointer(output)
            stream.src_size = source.count
            while true {
                stream.dst_ptr = output
                stream.dst_size = Self.chunk
                let status = compression_stream_process(&stream, flags)
                guard status != COMPRESSION_STATUS_ERROR else { throw CocoaError(.fileWriteUnknown) }
                let produced = Self.chunk - stream.dst_size
                if produced > 0 { try handle.write(contentsOf: UnsafeBufferPointer(start: output, count: produced)) }
                if status == COMPRESSION_STATUS_END { break }
                if !finalising, stream.src_size == 0 { break }
            }
        }
        pending.removeAll(keepingCapacity: true)
    }
}
