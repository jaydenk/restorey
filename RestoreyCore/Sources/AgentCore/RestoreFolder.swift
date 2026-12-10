import Foundation
import RestoreyCore

/// The new folder in Downloads a restore from the app writes into (design of 8 Dec 2026): making it, and what
/// becomes of it once restic has ended. The only code that touches the disk for a restore besides restic itself.
///
/// Every function here reads or changes the disk, so none runs on the runner's or the state's actor: the runner calls
/// them through `offActor`, and a Downloads folder on a volume that stops answering holds up that one restore, never
/// the agent (`StatusPathPurityTests`).
enum RestoreFolder {
    static func downloads(home: URL) -> URL { home.appendingPathComponent("Downloads", isDirectory: true) }

    /// Runs disk work off the caller's actor and waits for it.
    static func offActor<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await Task.detached(operation: work).value
    }

    /// Makes a folder named `name` in Downloads, or `name 2`, `name 3` … when that is taken, and returns it. The folder
    /// is made here, never by restic, and must not exist before (`withIntermediateDirectories` false on the last
    /// part): a restore can't write into a folder that was already there.
    static func make(named name: String, home: URL) throws -> URL {
        let fm = FileManager.default
        let directory = downloads(home: home)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        // A name taken between the look and the making fails the making, and the next name is tried.
        for _ in 0..<20 {
            let target = RestoreDestination.unused(name, in: directory) { fm.fileExists(atPath: $0.path) }
            do {
                try fm.createDirectory(at: target, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                return target
            } catch CocoaError.fileWriteFileExists {
                continue
            }
        }
        throw CocoaError(.fileWriteFileExists)
    }

    /// What becomes of the restore's folder once restic has ended: removed when nothing arrived in it, left as it is
    /// when everything asked for did, and otherwise renamed to say it is incomplete. Returns where it is now, or nil
    /// when it is gone or was never there.
    static func settle(_ target: URL, complete: Bool) -> URL? {
        let fm = FileManager.default
        guard let contents = try? fm.contentsOfDirectory(atPath: target.path) else { return nil }
        if contents.isEmpty {
            // `rmdir`, which removes only an empty folder: nothing that arrived since the look above can go with it.
            return rmdir(target.path) == 0 ? nil : target
        }
        if complete { return target }
        let marked = RestoreDestination.incomplete(target) { fm.fileExists(atPath: $0.path) }
        do {
            try fm.moveItem(at: target, to: marked)
            return marked
        } catch {
            return target
        }
    }

    /// The items of `selection` that aren't at their place under `target` once restic has ended: each arrives at its
    /// path below the folder the items share. A look at each one's own entry, following no link.
    static func missing(_ selection: RestoreSelection, in target: URL) -> [String] {
        guard let shared = selection.sharedFolder else { return [] }
        let prefix = shared == "/" ? "" : shared
        return selection.paths.filter { path in
            var info = stat()
            return lstat(target.path + path.dropFirst(prefix.count), &info) != 0
        }
    }

    /// Removes the folder at `path` if it is empty, and does nothing otherwise.
    static func removeIfEmpty(_ path: String) {
        rmdir(path)
    }

    /// Whether `path` is a folder a restore of this agent's makes: directly in Downloads and named as one
    /// (`RestoreDestination.name`). Recovery reads the path from the state file, and acts on nothing else. Decided
    /// from the text alone, as the agent itself wrote it: nothing is read from the disk and no link is followed.
    static func isRestoreFolder(_ path: String, home: URL) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard let name = parts.last, name.hasPrefix("Restored "), !parts.contains(".."), !parts.contains(".") else { return false }
        return parts.dropLast().joined(separator: "/") == downloads(home: home).path
    }

    /// The folder a marker from the state file names, when it is one a restore makes.
    static func url(ofMarked path: String, home: URL) -> URL? {
        isRestoreFolder(path, home: home) ? URL(fileURLWithPath: path, isDirectory: true) : nil
    }
}
