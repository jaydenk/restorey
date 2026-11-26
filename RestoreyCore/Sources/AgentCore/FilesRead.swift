import Darwin
import Foundation
import RestoreyCore
import Synchronization

/// What a backup read whole, for its run log (owner, 26 Nov 2026: build 846's backup read 16 GB from disk to add
/// 2.7 GB). restic reads every new or changed file from start to end, a file whose date changed but whose bytes didn't
/// included, and its verbose line gives neither the file's size nor what it read: `data_size` counts only data the
/// repository didn't have (restic 0.20.0 `internal/archiver/file_saver.go`, `if !known`). So the sizes are each file's
/// size now, looked up after the backup: close to what restic read, unless the file changed again since.
struct FilesRead: Sendable, Equatable {
    struct File: Sendable, Equatable {
        var path: String
        var bytes: Int64
    }

    var totalBytes: Int64
    var files: Int
    /// The biggest, biggest first, up to `FilesReadCollector.listed`.
    var biggest: [File]
    /// Paths restic reported that weren't there any more when looked up.
    var notFound = 0
    /// Paths past `FilesReadCollector.limit`, counted but not measured.
    var notKept = 0

    private static let locale = Locale(identifier: "en_AU")

    /// Nil: the look-up took longer than `FilesReadCollector.deadline`.
    static func logLine(_ read: FilesRead?) -> String {
        let head = "Files read whole (new or changed): "
        guard let read else {
            return head + "not measured, looking up their sizes took longer than "
                + BackupTimeline.elapsed(FilesReadCollector.deadline)
        }
        guard read.files > 0 || read.notFound > 0 || read.notKept > 0 else { return head + "none" }
        var notes: [String] = []
        if read.notFound > 0 { notes.append("\(read.notFound) no longer there") }
        if read.notKept > 0 { notes.append("\(read.notKept) more not measured") }
        let biggest = read.biggest.map { "\($0.path) \(size($0.bytes))" }.joined(separator: ", ")
        return head + "\(size(read.totalBytes)) in \(read.files) files, by their size now"
            + (notes.isEmpty ? "" : " (\(notes.joined(separator: ", ")))")
            + (biggest.isEmpty ? "" : "; biggest: \(biggest)")
    }

    private static func size(_ bytes: Int64) -> String { DisplayFormat.size(bytes, locale: locale) }
}

/// Keeps the paths of the files a backup reports new or changed (`collect` runs on restic's drain thread, so it only
/// appends), and measures them after it (`measure`, on a thread of its own, bounded).
final class FilesReadCollector: Sendable {
    /// More than any backup but a first one reports; a first one reads everything anyway.
    static let defaultLimit = 200_000
    static let listed = 10
    static let deadline: TimeInterval = 10

    private struct State {
        var paths: [String] = []
        var notKept = 0
    }

    private let limit: Int
    private let size: @Sendable (String) -> Int64?
    private let state = Mutex(State())

    init(limit: Int = FilesReadCollector.defaultLimit, size: @escaping @Sendable (String) -> Int64? = FilesReadCollector.lstatSize) {
        self.limit = limit
        self.size = size
    }

    func collect(_ message: ResticMessage) {
        guard case .verboseStatus(let item?) = message, item.action == "new" || item.action == "modified",
            !item.item.isEmpty, !item.item.hasSuffix("/")
        else { return }
        state.withLock { state in
            if state.paths.count < limit { state.paths.append(item.item) } else { state.notKept += 1 }
        }
    }

    /// Nil when looking the sizes up takes longer than `deadline` seconds (a disk that stopped answering, say).
    func measure(deadline: TimeInterval = FilesReadCollector.deadline) async -> FilesRead? {
        let (paths, notKept) = state.withLock { ($0.paths, $0.notKept) }
        let size = self.size
        return await OwnThread.run(named: "restorey.files-read", qualityOfService: .utility, deadline: deadline, orElse: nil) {
            var read = FilesRead(totalBytes: 0, files: 0, biggest: [], notKept: notKept)
            var all: [FilesRead.File] = []
            for path in paths {
                guard let bytes = size(path) else {
                    read.notFound += 1
                    continue
                }
                read.totalBytes += bytes
                read.files += 1
                all.append(.init(path: path, bytes: bytes))
            }
            read.biggest = Array(all.sorted { $0.bytes > $1.bytes }.prefix(Self.listed))
            return Optional(read)
        }
    }

    /// The file's size, not following a symbolic link (restic stores a link as a link). Nil when it isn't there.
    @Sendable static func lstatSize(_ path: String) -> Int64? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return Int64(info.st_size)
    }
}
