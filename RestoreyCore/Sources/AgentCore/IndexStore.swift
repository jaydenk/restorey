import CryptoKit
import Foundation
import RestoreyCore

/// The backup listings kept on disk (design of 8 Dec 2026, browsing): `<caches>/listings/<plan>/<snapshot>.listing`,
/// each the names of everything one backup holds (`SnapshotIndex`). Disposable: removing one costs only reading that
/// backup again.
///
/// Every function here reads or changes the disk, so none runs on the runner's or the state's actor: the runner calls
/// them through `RestoreFolder.offActor` (`StatusPathPurityTests`).
enum IndexStore {
    /// The most the listings may take together before the least recently used go. A home folder's is about 21 MB.
    static let limitBytes: Int64 = 2_000_000_000

    /// The listing for a backup when there is one, marking it as just used (its modification date, which is what
    /// `prune` goes by).
    static func existing(caches: URL, planID: UUID, snapshotID: String) -> URL? {
        let url = SnapshotIndex.url(caches: caches, planID: planID, snapshotID: snapshotID)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return url
    }

    /// The listing's compressed contents, once every chunk has opened with the plan's `key` (nil: it has none yet),
    /// marking it as just used. A listing that doesn't open (another key, another plan's or backup's, damaged, cut
    /// short, from before encryption) is removed, so it is read again rather than shown. Holds the compressed stream
    /// (about 21 MB for a home folder), never the listing decompressed.
    ///
    /// Opening is the whole check: the writer seals the last chunk only once restic has listed everything, so a file
    /// that opens is whole, and is this plan's and this backup's.
    static func open(caches: URL, planID: UUID, snapshotID: String, key: SymmetricKey?) -> Data? {
        guard let url = existing(caches: caches, planID: planID, snapshotID: snapshotID) else { return nil }
        if let key, let contents = try? SnapshotIndex.decrypt(url, key: key, planID: planID, expecting: snapshotID) {
            return contents
        }
        try? FileManager.default.removeItem(at: url)
        return nil
    }

    /// Removes the plan's listings for backups not in `keeping` (nil: keeps them all) and, with `unfinished`, any
    /// unfinished file, then, while every plan's listings together pass `limitBytes`, the least recently used. Returns
    /// how many went.
    ///
    /// `unfinished` only when no read can be writing one, so from the end of a read (one at a time): the prune after a
    /// list of backups runs beside a read, and taking its file away would fail it at the rename.
    @discardableResult
    static func prune(caches: URL, planID: UUID, keeping: Set<String>?, limitBytes: Int64, unfinished: Bool = true) -> Int {
        let fm = FileManager.default
        var removed = 0
        let directory = SnapshotIndex.directory(caches: caches, planID: planID)
        for name in (try? fm.contentsOfDirectory(atPath: directory.path)) ?? [] {
            let url = directory.appendingPathComponent(name, isDirectory: false)
            let snapshot = url.pathExtension == "listing" ? url.deletingPathExtension().lastPathComponent : nil
            if let snapshot, keeping?.contains(snapshot) != false { continue }
            if snapshot == nil, !unfinished { continue }
            if (try? fm.removeItem(at: url)) != nil { removed += 1 }
        }
        var files = all(caches: caches)
        var total = files.reduce(0) { $0 + $1.bytes }
        files.sort { $0.used < $1.used }
        for file in files where total > limitBytes {
            if !unfinished, file.url.pathExtension != "listing" { continue }
            guard (try? fm.removeItem(at: file.url)) != nil else { continue }
            total -= file.bytes
            removed += 1
        }
        return removed
    }

    /// What every plan's listings take on disk.
    static func totalBytes(caches: URL) -> Int64 {
        all(caches: caches).reduce(0) { $0 + $1.bytes }
    }

    static func remove(caches: URL, planID: UUID) {
        try? FileManager.default.removeItem(at: SnapshotIndex.directory(caches: caches, planID: planID))
    }

    /// Removes every listing. Nothing there is no error.
    static func clear(caches: URL) {
        try? FileManager.default.removeItem(at: SnapshotIndex.directory(caches: caches))
    }

    private static func all(caches: URL) -> [(url: URL, bytes: Int64, used: Date)] {
        let fm = FileManager.default
        let root = SnapshotIndex.directory(caches: caches)
        var found: [(url: URL, bytes: Int64, used: Date)] = []
        for plan in (try? fm.contentsOfDirectory(atPath: root.path)) ?? [] {
            let directory = root.appendingPathComponent(plan, isDirectory: true)
            for name in (try? fm.contentsOfDirectory(atPath: directory.path)) ?? [] {
                let url = directory.appendingPathComponent(name, isDirectory: false)
                guard let attributes = try? fm.attributesOfItem(atPath: url.path),
                    let size = attributes[.size] as? NSNumber
                else { continue }
                found.append((url, size.int64Value, attributes[.modificationDate] as? Date ?? .distantPast))
            }
        }
        return found
    }
}
