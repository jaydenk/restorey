import Foundation

/// Empties restic's cache folder (`--cache-dir`, one sub-folder per repository ID) for Settings ▸ General's "Clear…"
/// (release design, "Clear restic's cache"). Backups aren't affected: restic downloads what it needs again.
///
/// What is removed is only ever inside the folder, and never the folder itself. The walk goes by file descriptor: the
/// folder is opened with `O_NOFOLLOW`, each entry is named by its folder's own listing and looked at with
/// `fstatat(AT_SYMLINK_NOFOLLOW)` relative to that folder's descriptor, a real sub-folder is entered with
/// `openat(O_NOFOLLOW)`, emptied the same way and removed with `unlinkat(AT_REMOVEDIR)`, and anything else (a file, a
/// link) is removed with `unlinkat`. No path is ever resolved, so a link is removed as a link, what it points to is
/// never reached, and a sub-folder swapped for a link mid-walk fails to open rather than leading outside. The caller
/// makes sure restic isn't running (`RepositoryQueues.runExclusively`). It blocks on the file system, so it belongs on a
/// thread of its own (`OwnThread`).
public enum CacheClear {
    /// Some entries couldn't be removed; the rest were.
    public struct Incomplete: Error, Equatable, CustomStringConvertible {
        /// What couldn't be removed, relative to the folder: a sub-folder whose contents couldn't all be removed isn't
        /// named again, what it kept is; one that couldn't be opened is named itself.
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

    private static let folderFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC

    /// Removes what is in `directory`, never the folder itself. Returns the bytes freed (`st_size` of the regular files
    /// removed; a link frees nothing of its target). A folder that doesn't exist frees nothing. Throws `Incomplete`,
    /// having removed the rest, when an entry can't be removed, and `Unreadable`, having removed nothing, when the
    /// folder can't be opened or listed, or is a link or not a folder.
    public static func clear(_ directory: URL) throws -> Int64 {
        let fd = open(directory.path, folderFlags)
        if fd < 0 {
            let code = errno
            if code == ENOENT { return 0 }
            // `O_NOFOLLOW` on a link gives ELOOP; `O_DIRECTORY` on anything else that isn't a folder gives ENOTDIR.
            if code == ELOOP || code == ENOTDIR { throw Unreadable(reason: "it isn’t a folder") }
            throw Unreadable(reason: String(cString: strerror(code)))
        }
        defer { close(fd) }
        guard let names = entries(of: fd) else { throw Unreadable(reason: "its folder can’t be listed") }
        var removal = Removal()
        _ = removal.empty(fd, names: names, relative: "")
        guard removal.failed.isEmpty else { throw Incomplete(paths: removal.failed, freed: removal.freed) }
        return removal.freed
    }

    /// The names in the folder open at `fd`, without `.` and `..`, read in full before anything is removed (removing
    /// entries while `readdir` walks the same folder may skip some). Nil when the folder can't be listed. Reads through a
    /// duplicate of `fd`, which `closedir` closes, so `fd` stays the caller's.
    private static func entries(of fd: Int32) -> [String]? {
        let listing = dup(fd)
        guard listing >= 0 else { return nil }
        guard let dir = fdopendir(listing) else {
            close(listing)  // still ours: `fdopendir` takes the descriptor only when it succeeds
            return nil
        }
        defer { closedir(dir) }
        var names: [String] = []
        while true {
            errno = 0
            guard let entry = readdir(dir) else { return errno == 0 ? names : nil }
            let name = withUnsafeBytes(of: entry.pointee.d_name) { raw in
                String(decoding: raw.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self)
            }
            if name != ".", name != ".." { names.append(name) }
        }
    }

    private struct Removal {
        var freed: Int64 = 0
        var failed: [String] = []

        /// Removes every entry of the folder open at `fd` (whose listing is `names`). True when all of them went.
        mutating func empty(_ fd: Int32, names: [String], relative: String) -> Bool {
            var allGone = true
            for name in names.sorted() {
                let entry = relative.isEmpty ? name : relative + "/" + name
                // A name from the folder's own listing is one component; anything else is never acted on.
                guard !name.isEmpty, !name.contains("/") else {
                    failed.append(entry)
                    allGone = false
                    continue
                }
                if !remove(name, in: fd, entry: entry) { allGone = false }
            }
            return allGone
        }

        /// Removes one entry of the folder open at `fd`: a real sub-folder after emptying it, anything else (a file, a
        /// link) with `unlinkat`. One already gone counts as removed.
        private mutating func remove(_ name: String, in fd: Int32, entry: String) -> Bool {
            var info = stat()
            guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { return noteFailure(entry, errno) }
            guard (info.st_mode & S_IFMT) == S_IFDIR else {
                guard unlinkat(fd, name, 0) == 0 else { return noteFailure(entry, errno) }
                if (info.st_mode & S_IFMT) == S_IFREG { freed += Int64(info.st_size) }
                return true
            }
            let child = openat(fd, name, CacheClear.folderFlags)
            guard child >= 0 else { return noteFailure(entry, errno) }
            let emptied: Bool
            if let names = CacheClear.entries(of: child) {
                // A sub-folder that kept something isn't named again: what it kept is.
                emptied = empty(child, names: names, relative: entry)
            } else {
                failed.append(entry)
                emptied = false
            }
            close(child)
            guard emptied else { return false }
            guard unlinkat(fd, name, AT_REMOVEDIR) == 0 else { return noteFailure(entry, errno) }
            return true
        }

        /// False, with `entry` noted, unless `code` (the `errno` of the call that failed) says it is already gone.
        private mutating func noteFailure(_ entry: String, _ code: Int32) -> Bool {
            if code == ENOENT { return true }
            failed.append(entry)
            return false
        }
    }
}
