import Foundation

/// The pack files in a repository's cache folder, by size (the folder-listings check). restic saves every pack file
/// that holds folder listings (tree blobs) into its cache as it uploads it, at `<cache>/<repository id>/data/<2 hex>/<pack id>`,
/// so the pack files that appear there during a backup are the listings the backup stored, at the size they were stored.
public struct CachePacks: Sendable, Equatable {
    /// Path relative to the folder listed, to size in bytes, for every regular file under it.
    public var sizes: [String: Int64]

    public init(sizes: [String: Int64] = [:]) {
        self.sizes = sizes
    }

    /// What is under `dataFolder` now. A folder that doesn't exist gives an empty result (restic hasn't cached anything
    /// yet); any other read error gives nil, so a caller never mistakes an unreadable folder for a backup that stored nothing.
    public static func list(_ dataFolder: URL) -> CachePacks? {
        let fm = FileManager.default
        var info = stat()
        if lstat(dataFolder.path, &info) != 0 { return errno == ENOENT ? CachePacks() : nil }
        guard (info.st_mode & S_IFMT) == S_IFDIR || (info.st_mode & S_IFMT) == S_IFLNK else { return nil }
        var failed = false
        guard
            let enumerator = fm.enumerator(
                at: dataFolder, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                options: [],
                errorHandler: { _, _ in
                    failed = true
                    return false
                })
        else { return nil }
        // The enumerator reports resolved paths (`/private/var` for `/var`), so strip the resolved base.
        let base = dataFolder.resolvingSymlinksInPath().path
        var sizes: [String: Int64] = [:]
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]) else {
                failed = true
                continue
            }
            guard values.isRegularFile == true else { continue }
            guard let (relative, size) = entry(fullPath: url.resolvingSymlinksInPath().path, base: base, size: values.fileSize)
            else {
                failed = true
                continue
            }
            sizes[relative] = size
        }
        return failed ? nil : CachePacks(sizes: sizes)
    }

    /// A file's key (its path under `base`) and size, or nil when either can't be trusted: a path outside `base` would
    /// collide with others on one key, and a size that couldn't be read must not count as 0.
    static func entry(fullPath: String, base: String, size: Int?) -> (String, Int64)? {
        guard let size, fullPath.hasPrefix(base + "/") else { return nil }
        return (String(fullPath.dropFirst(base.count + 1)), Int64(size))
    }

    /// Bytes in the files of `after` that weren't in `before`: what was stored in between. A file removed in between
    /// takes nothing off.
    public static func storedBytes(before: CachePacks, after: CachePacks) -> Int64 {
        after.sizes.reduce(into: 0) { total, entry in
            if before.sizes[entry.key] == nil { total += entry.value }
        }
    }

    /// `<cache>/<repository id>/data`, where restic keeps the pack files it cached.
    public static func dataFolder(cacheDirectory: URL, repositoryID: String) -> URL {
        cacheDirectory.appendingPathComponent(repositoryID, isDirectory: true).appendingPathComponent("data", isDirectory: true)
    }
}
