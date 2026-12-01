import Foundation

/// Empties restic's cache folder (`--cache-dir`, one sub-folder per repository ID) for Settings ▸ General's "Clear…"
/// (release design, "Clear restic's cache"). Backups aren't affected: restic downloads what it needs again.
///
/// What is removed is only ever inside the folder, and never the folder itself. Each entry is named from its folder's
/// listing, checked to be a direct child of that folder, and looked at with `lstat`, which doesn't follow links: a
/// sub-folder is emptied the same way and then removed, anything else (a file, a link) is unlinked. So a link is
/// removed as a link and what it points to is never reached. The caller makes sure restic isn't running
/// (`RepositoryQueues.runExclusively`); this only reads and removes files. It blocks on the file system, so it belongs
/// on a thread of its own (`OwnThread`).
public enum CacheClear {
    /// Some entries couldn't be removed; the rest were.
    public struct Incomplete: Error, Equatable, CustomStringConvertible {
        /// What couldn't be removed, relative to the folder, deepest first within each sub-folder: a sub-folder whose
        /// contents couldn't all be removed isn't named again.
        public var paths: [String]
        /// The bytes freed by what was removed.
        public var freed: Int64

        public var description: String {
            let named = paths.prefix(3).joined(separator: ", ")
            let more = paths.count > 3 ? " and \(paths.count - 3) more" : ""
            return "Restorey couldn’t remove everything in restic’s cache: \(named)\(more)"
        }
    }

    /// The folder itself couldn't be read, or isn't a folder; nothing was removed.
    public struct Unreadable: Error, Equatable, CustomStringConvertible {
        public var reason: String
        public var description: String { "Restorey couldn’t clear restic’s cache: \(reason)" }
    }

    /// Removes what is in `directory`, never the folder itself. Returns the bytes freed (regular files' sizes; a link
    /// frees nothing of its target). A folder that doesn't exist frees nothing. Throws `Incomplete`, having removed the
    /// rest, when an entry can't be removed, and `Unreadable` when the folder can't be listed or isn't a folder.
    public static func clear(_ directory: URL) throws -> Int64 {
        let folder = directory.path
        var info = stat()
        if lstat(folder, &info) != 0 {
            if errno == ENOENT { return 0 }
            throw Unreadable(reason: String(cString: strerror(errno)))
        }
        guard (info.st_mode & S_IFMT) == S_IFDIR else { throw Unreadable(reason: "it isn’t a folder") }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else {
            throw Unreadable(reason: "its folder can’t be listed")
        }
        var removal = Removal()
        _ = removal.empty(folder, names: names, relative: "")
        guard removal.failed.isEmpty else { throw Incomplete(paths: removal.failed, freed: removal.freed) }
        return removal.freed
    }

    private struct Removal {
        var freed: Int64 = 0
        var failed: [String] = []

        /// Removes every entry of `folder` (whose listing is `names`). True when all of them went.
        mutating func empty(_ folder: String, names: [String], relative: String) -> Bool {
            var allGone = true
            for name in names.sorted() {
                let path = folder + "/" + name
                let entry = relative.isEmpty ? name : relative + "/" + name
                guard isDirectChild(path, name: name, of: folder) else {
                    failed.append(entry)
                    allGone = false
                    continue
                }
                if !remove(path, entry: entry) { allGone = false }
            }
            return allGone
        }

        /// Removes one entry: a real folder after emptying it, anything else (a file, a link) with `unlink`. One that
        /// is already gone counts as removed.
        private mutating func remove(_ path: String, entry: String) -> Bool {
            var info = stat()
            if lstat(path, &info) != 0 { return noteFailure(entry) }
            if (info.st_mode & S_IFMT) == S_IFDIR {
                guard let names = try? FileManager.default.contentsOfDirectory(atPath: path) else {
                    return noteFailure(entry)
                }
                // A sub-folder that kept something isn't named again: what it kept is.
                guard empty(path, names: names, relative: entry) else { return false }
                return rmdir(path) == 0 || noteFailure(entry)
            }
            guard unlink(path) == 0 else { return noteFailure(entry) }
            if (info.st_mode & S_IFMT) == S_IFREG { freed += Int64(info.st_size) }
            return true
        }

        /// False, with `entry` noted, unless the entry is simply gone already (`ENOENT`).
        private mutating func noteFailure(_ entry: String) -> Bool {
            if errno == ENOENT { return true }
            failed.append(entry)
            return false
        }

        /// `path` is `folder`'s entry `name` and nothing else: one path component, not `.` or `..`.
        private func isDirectChild(_ path: String, name: String, of folder: String) -> Bool {
            !name.isEmpty && name != "." && name != ".." && !name.contains("/")
                && (path as NSString).deletingLastPathComponent == folder
        }
    }
}
