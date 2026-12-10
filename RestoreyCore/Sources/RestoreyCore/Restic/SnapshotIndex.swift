import Compression
import CryptoKit
import Foundation

public enum SnapshotIndexError: Error, Equatable {
    /// The file isn't there, can't be read, or isn't an index (a listing from before encryption is one of these).
    case unreadable
    /// An index in a format this build doesn't know.
    case wrongVersion
    /// A whole index, of another backup.
    case wrongSnapshot
    /// An index that stops before its end: restic never finished the listing it was made from.
    case truncated
    /// A file that doesn't open with the plan's key: altered, cut short, its chunks reordered, written for another
    /// plan or backup, or under a key since replaced.
    case unauthentic
}

/// The index of one backup's contents (design of 8 Dec 2026): every entry restic's `ls` gave, kept compactly,
/// compressed and encrypted, so the Restore Files window can browse and search a backup without asking restic again.
///
/// The file (owner, 8 Dec 2026: the listings are encrypted, since they name everything backed up):
///
/// - A clear header of `headerSize` bytes: `RLSE`, the format version (little-endian), the snapshot's 64-character
///   ID, and 32 random bytes chosen for this file alone.
/// - Then the lzfse stream in chunks of `chunkSize` bytes (the last shorter, and an empty listing still has one),
///   each sealed with AES-256-GCM and stored as its ciphertext and 16-byte tag, without its nonce.
/// - The chunks' key is derived (HKDF-SHA256) from the plan's key and the file's random bytes, so two files never
///   share a key and a nonce whatever their random parts. Each chunk's nonce is the first four random bytes and the
///   chunk's number (8 bytes, big-endian). Authenticated with each chunk: the whole clear header, the plan's ID, the
///   chunk's number and whether it is the last. So a file cut short at a chunk boundary, with chunks swapped, a byte
///   changed, or moved from another plan or backup fails to open.
///
/// Inside the lzfse stream: `RLST`, the format version, the snapshot's ID, then one record per entry (depth, kind,
/// size, modified time in whole seconds, name), and last an end mark with the number of entries. Integers are
/// little-endian. A stream without that end mark, or whose count differs, is not a backup's contents.
///
/// Only the agent opens the file (it holds the key, in the Keychain); the app gets the decrypted lzfse stream from it
/// and parses that (`parse(compressed:expecting:)`). Mode 0600, in the user's Caches, and disposable.
public enum SnapshotIndex {
    /// 2: encrypted. A file of version 1 (a bare lzfse stream) has no `RLSE` and is unreadable.
    public static let formatVersion: UInt32 = 2
    static let magic: [UInt8] = Array("RLST".utf8)
    static let fileMagic: [UInt8] = Array("RLSE".utf8)
    /// A depth no entry has, marking the end. The count follows it.
    static let endMark: UInt16 = 0

    /// Bytes of the compressed stream in each chunk but the last.
    static let chunkSize = 1 << 20
    static let tagSize = 16
    static let randomSize = 32
    /// Magic, version, snapshot ID, the file's random bytes.
    static let headerSize = 4 + 4 + 64 + randomSize

    /// `<caches>/listings/<plan>/<snapshot>.listing`: by plan, since the agent knows a plan's ID and a plan's
    /// listings go with it.
    public static func url(caches: URL, planID: UUID, snapshotID: String) -> URL {
        directory(caches: caches, planID: planID).appendingPathComponent("\(snapshotID).listing", isDirectory: false)
    }

    public static func directory(caches: URL, planID: UUID) -> URL {
        directory(caches: caches).appendingPathComponent(planID.uuidString, isDirectory: true)
    }

    public static func directory(caches: URL) -> URL {
        caches.appendingPathComponent("listings", isDirectory: true)
    }

    // MARK: The key

    /// A new plan key: 256 random bits.
    public static func makeKey() -> SymmetricKey { SymmetricKey(size: .bits256) }

    /// The key as the Keychain keeps it (the secret store holds text): base64.
    public static func text(of key: SymmetricKey) -> String {
        key.withUnsafeBytes { Data($0) }.base64EncodedString()
    }

    /// The key kept as `text`, or nil when it isn't 256 bits in base64.
    public static func key(fromText text: String) -> SymmetricKey? {
        guard let data = Data(base64Encoded: text), data.count == 32 else { return nil }
        return SymmetricKey(data: data)
    }

    // MARK: Reading

    /// Every entry of the index at `url`, in restic's order, as values. For tests and small backups: a home folder is
    /// over a million strings, which `readPacked` avoids.
    public static func read(
        _ url: URL, key: SymmetricKey, planID: UUID, expecting snapshotID: String
    ) throws(SnapshotIndexError) -> [IndexEntry] {
        let packed = try readPacked(url, key: key, planID: planID, expecting: snapshotID)
        return (0..<packed.count).map { packed.entry($0) }
    }

    /// The index at `url` as columns, names in one block. Reads, decrypts and decompresses the whole file: never call
    /// it on an actor or the main actor.
    public static func readPacked(
        _ url: URL, key: SymmetricKey, planID: UUID, expecting snapshotID: String
    ) throws(SnapshotIndexError) -> PackedIndex {
        try parse(compressed: try decrypt(url, key: key, planID: planID, expecting: snapshotID), expecting: snapshotID)
    }

    /// The lzfse stream the file at `url` holds, once every chunk has opened with `key` for this plan and backup.
    /// The listing stays compressed: this is what the agent hands the app.
    public static func decrypt(
        _ url: URL, key: SymmetricKey, planID: UUID, expecting snapshotID: String
    ) throws(SnapshotIndexError) -> Data {
        guard let contents = try? Data(contentsOf: url) else { throw .unreadable }
        return try decrypt(contents: contents, key: key, planID: planID, expecting: snapshotID)
    }

    public static func decrypt(
        contents: Data, key: SymmetricKey, planID: UUID, expecting snapshotID: String
    ) throws(SnapshotIndexError) -> Data {
        // A bare `Data` from `contentsOf:` starts at 0, but a slice handed in need not.
        let file = contents.startIndex == 0 ? contents : Data(contents)
        guard file.count >= 8, Array(file[0..<4]) == fileMagic else { throw .unreadable }
        let version = file[4..<8].withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)) }
        guard version == formatVersion else { throw .wrongVersion }
        guard file.count >= headerSize else { throw .unauthentic }
        guard String(decoding: file[8..<72], as: UTF8.self) == snapshotID else { throw .wrongSnapshot }
        let header = file[0..<headerSize]
        let cipher = ChunkCipher(key: key, header: header, planID: planID)
        var output = Data()
        output.reserveCapacity(file.count - headerSize)
        var offset = headerSize
        var number: UInt64 = 0
        let whole = chunkSize + tagSize
        while true {
            let remaining = file.count - offset
            // What follows a full chunk decides whether it is the last: the writer seals a chunk as not last only
            // once more of the stream has come, so a file cut at a boundary ends on a chunk not marked last.
            let last = remaining <= whole
            let length = last ? remaining : whole
            guard length >= tagSize else { throw .unauthentic }
            let sealed = file[offset..<offset + length]
            guard let plain = cipher.open(sealed, number: number, last: last) else { throw .unauthentic }
            output.append(plain)
            if last { return output }
            offset += length
            number += 1
        }
    }

    /// The listing in `compressed` (the lzfse stream, as `decrypt` gives it) as columns, after checking it is whole
    /// and this backup's. Decompresses it all: never call it on the main actor.
    public static func parse(compressed: Data, expecting snapshotID: String) throws(SnapshotIndexError) -> PackedIndex {
        guard !compressed.isEmpty, let data = try? (compressed as NSData).decompressed(using: .lzfse) as Data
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

    /// Seals and opens one file's chunks: its own key, its nonces and what each chunk authenticates.
    struct ChunkCipher {
        private let fileKey: SymmetricKey
        private let noncePrefix: Data
        /// The header and the plan, the part of the authenticated data every chunk shares.
        private let shared: Data

        init(key: SymmetricKey, header: Data, planID: UUID) {
            let header = Data(header)
            let random = header.suffix(SnapshotIndex.randomSize)
            let plan = withUnsafeBytes(of: planID.uuid) { Data($0) }
            fileKey = HKDF<SHA256>.deriveKey(
                inputKeyMaterial: key, salt: random, info: Data("Restorey backup listing".utf8) + plan,
                outputByteCount: 32)
            noncePrefix = Data(random.prefix(4))
            shared = header + plan
        }

        private func nonce(_ number: UInt64) -> AES.GCM.Nonce {
            var bytes = noncePrefix
            withUnsafeBytes(of: number.bigEndian) { bytes.append(contentsOf: $0) }
            // Twelve bytes, which is all `Nonce(data:)` checks.
            return try! AES.GCM.Nonce(data: bytes)
        }

        private func authenticated(_ number: UInt64, last: Bool) -> Data {
            var data = shared
            withUnsafeBytes(of: number.bigEndian) { data.append(contentsOf: $0) }
            data.append(last ? 1 : 0)
            return data
        }

        func seal(_ plain: some DataProtocol, number: UInt64, last: Bool) throws -> Data {
            let box = try AES.GCM.seal(plain, using: fileKey, nonce: nonce(number), authenticating: authenticated(number, last: last))
            return box.ciphertext + box.tag
        }

        func open(_ sealed: Data, number: UInt64, last: Bool) -> Data? {
            let sealed = Data(sealed)
            guard sealed.count >= SnapshotIndex.tagSize,
                let box = try? AES.GCM.SealedBox(
                    nonce: nonce(number), ciphertext: sealed.prefix(sealed.count - SnapshotIndex.tagSize),
                    tag: sealed.suffix(SnapshotIndex.tagSize))
            else { return nil }
            return try? AES.GCM.open(box, using: fileKey, authenticating: authenticated(number, last: last))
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

/// Writes an index as restic's listing streams in, compressing and encrypting as it goes: the listing is never held
/// in memory, beyond a chunk of the compressed stream waiting to be sealed. The file is written under a temporary name
/// and takes its real one only in `finish`, once the caller knows restic ended well; `abandon` removes it. Only
/// `finish` seals the last chunk, so an unfinished file never opens. Not thread-safe: one writer, one thread at a time.
public final class SnapshotIndexWriter {
    private let partial: URL
    private let handle: FileHandle
    private var stream: compression_stream
    private var pending: [UInt8] = []
    private let output: UnsafeMutablePointer<UInt8>
    /// Compressed bytes not yet sealed.
    private var unsealed: [UInt8] = []
    private let cipher: SnapshotIndex.ChunkCipher
    private var chunkNumber: UInt64 = 0
    private var count = 0
    private var ended = false

    private static let chunk = 1 << 20

    /// `key` is the plan's (`SnapshotIndex.makeKey`), held by the agent. `formatVersion` is for tests of a later
    /// format.
    public init(
        snapshotID: String, planID: UUID, key: SymmetricKey, partial: URL,
        formatVersion: UInt32 = SnapshotIndex.formatVersion
    ) throws {
        precondition(snapshotID.utf8.count == 64, "a full snapshot ID")
        self.partial = partial
        var header = Data(SnapshotIndex.fileMagic)
        withUnsafeBytes(of: formatVersion.littleEndian) { header.append(contentsOf: $0) }
        header += Data(snapshotID.utf8)
        var random = [UInt8](repeating: 0, count: SnapshotIndex.randomSize)
        guard SecRandomCopyBytes(kSecRandomDefault, random.count, &random) == errSecSuccess else {
            throw CocoaError(.fileWriteUnknown)
        }
        header += random
        cipher = SnapshotIndex.ChunkCipher(key: key, header: header, planID: planID)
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
            try? handle.close()
            throw CocoaError(.fileWriteUnknown)
        }
        do {
            try handle.write(contentsOf: header)
        } catch {
            compression_stream_destroy(&stream)
            output.deallocate()
            try? handle.close()
            throw error
        }
        pending.reserveCapacity(Self.chunk + 1024)
        unsealed.reserveCapacity(SnapshotIndex.chunkSize * 2)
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
    /// the end mark is what says the listing is whole, and the last chunk is sealed only here.
    public func finish(renamingTo final: URL) throws -> Int {
        put(SnapshotIndex.endMark)
        put(UInt64(count))
        try compress(finalising: true)
        try sealLast()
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

    /// Writes out what has been appended, sealed as a whole file, but without the listing's end mark: as if restic
    /// had stopped here and the end mark were all that was missing. For the inner stream's own check.
    func flushForTesting() throws {
        try compress(finalising: true)
        try sealLast()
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
                if produced > 0 { unsealed.append(contentsOf: UnsafeBufferPointer(start: output, count: produced)) }
                if status == COMPRESSION_STATUS_END { break }
                if !finalising, stream.src_size == 0 { break }
            }
        }
        pending.removeAll(keepingCapacity: true)
        try sealFullChunks()
    }

    /// Seals every whole chunk that more of the stream follows, as not the last: the reader takes a file's final
    /// chunk for the last, so one never ends a file unless `finish` sealed it so.
    private func sealFullChunks() throws {
        let size = SnapshotIndex.chunkSize
        var start = 0
        while unsealed.count - start > size {
            try seal(unsealed[start..<start + size], last: false)
            start += size
        }
        if start > 0 { unsealed.removeFirst(start) }
    }

    private func sealLast() throws {
        try seal(unsealed[...], last: true)
        unsealed.removeAll()
    }

    private func seal(_ plain: ArraySlice<UInt8>, last: Bool) throws {
        // A nonce is never used twice under a file's key: the number only goes up, and stopping before it wraps is
        // out of reach (a chunk is a mebibyte).
        precondition(chunkNumber < UInt64.max, "too many chunks for one file")
        try handle.write(contentsOf: try cipher.seal(plain, number: chunkNumber, last: last))
        chunkNumber += 1
    }
}
