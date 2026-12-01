import Darwin
import Foundation
import RestoreyCore
import Synchronization

/// What a backup read whole, for its run log (owner, 26 Nov 2026: build 846's backup read 16 GB from disk to add
/// 2.7 GB). restic reads every new or changed file from start to end, a file whose date changed but whose bytes didn't
/// included, and its verbose line gives neither the file's size nor what it read: `data_size` counts only data the
/// repository didn't have (restic 0.20.0 `internal/archiver/file_saver.go`, `if !known`). So each file's size is looked
/// up as its line arrives, just after restic read it.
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
    /// Paths past `FilesReadCollector.limit`, or still waiting for their look-up at the deadline.
    var notMeasured = 0

    private static let locale = Locale(identifier: "en_AU")

    /// Nil: an earlier backup's look-up is still waiting on the disk, so this backup's weren't made.
    static func logLine(_ read: FilesRead?) -> String {
        let head = "Files read whole (new or changed): "
        guard let read else { return head + "not measured, an earlier backup’s look-up is still waiting on the disk" }
        guard read.files > 0 || read.notFound > 0 || read.notMeasured > 0 else { return head + "none" }
        var notes: [String] = []
        if read.notFound > 0 { notes.append("\(read.notFound) no longer there") }
        if read.notMeasured > 0 { notes.append("\(read.notMeasured) more not measured") }
        let biggest = read.biggest.map { "\($0.path) \(size($0.bytes))" }.joined(separator: ", ")
        return head + "\(size(read.totalBytes)) in \(read.files) files, by their size as restic read them"
            + (notes.isEmpty ? "" : " (\(notes.joined(separator: ", ")))")
            + (biggest.isEmpty ? "" : "; biggest: \(biggest)")
    }

    private static func size(_ bytes: Int64) -> String { DisplayFormat.size(bytes, locale: locale) }

    /// Counts `file`, and keeps it if it is among the `limit` biggest, biggest first.
    mutating func add(_ file: File, limit: Int) {
        totalBytes += file.bytes
        files += 1
        guard biggest.count < limit || file.bytes > biggest[biggest.count - 1].bytes else { return }
        biggest.insert(file, at: biggest.firstIndex { $0.bytes < file.bytes } ?? biggest.endIndex)
        if biggest.count > limit { biggest.removeLast() }
    }
}

/// Lets at most one look-up thread in the process be stuck (review I2's rule for blocking work that can hang and
/// can't be stopped): a backup's look-ups start only when no earlier backup's thread is still running.
public final class FilesReadGate: Sendable {
    /// The agent's: it has one runner, and so one gate.
    public static let shared = FilesReadGate()
    private let held = Mutex(false)

    public init() {}

    func enter() -> Bool {
        held.withLock { held in
            if held { return false }
            held = true
            return true
        }
    }

    func leave() { held.withLock { $0 = false } }
}

/// Looks up the size of each file a backup reports new or changed, on a thread of its own while restic runs.
///
/// Why then, and not after the backup: just after restic read a file, the kernel still holds the file's details in
/// memory, so the look-up costs a few microseconds. By the end of a walk of 1.36 million files it no longer does
/// (26 Nov 2026: `kern.maxvnodes` 263168, the cache recycling continually), and each look-up reads the disk again:
/// 37017 files took longer than 10 s at utility priority after build 847's first backup.
///
/// `collect` runs on restic's drain thread, so it only appends and signals: a look-up that hangs never holds up
/// restic's output.
final class FilesReadCollector: Sendable {
    /// More than any backup but a first one reports; a first one reads everything anyway.
    static let defaultLimit = 200_000
    static let listed = 10
    /// How long `measure` waits for look-ups still to be made once restic has finished.
    static let deadline: TimeInterval = 10

    private struct State {
        var pending: [String] = []
        var next = 0
        var read = FilesRead(totalBytes: 0, files: 0, biggest: [])
        var lookingUp = false
        var started = false
        /// The gate was held by an earlier backup's thread: nothing is measured.
        var refused = false
        /// `measure` has been called: no more paths are taken, and the thread ends once none is pending.
        var ended = false
        /// `measure` has returned: the thread ends after the look-up it is in, if any, discarding it.
        var closed = false
    }

    private let limit: Int
    private let size: @Sendable (String) -> Int64?
    private let gate: FilesReadGate
    private let state = Mutex(State())
    private let work = DispatchSemaphore(value: 0)
    private let finished = DispatchSemaphore(value: 0)

    init(
        limit: Int = FilesReadCollector.defaultLimit,
        size: @escaping @Sendable (String) -> Int64? = FilesReadCollector.lstatSize, gate: FilesReadGate = .shared
    ) {
        self.limit = limit
        self.size = size
        self.gate = gate
    }

    func collect(_ message: ResticMessage) {
        guard case .verboseStatus(let item?) = message, item.action == "new" || item.action == "modified",
            !item.item.isEmpty, !item.item.hasSuffix("/")
        else { return }
        let start = state.withLock { state -> Bool? in
            guard !state.ended else { return nil }
            guard state.pending.count < limit else {
                state.read.notMeasured += 1
                return nil
            }
            state.pending.append(item.item)
            defer { state.started = true }
            return !state.started
        }
        guard let start else { return }
        if start { startThread() }
        work.signal()
    }

    /// What was measured, once the look-ups still to be made are done or `deadline` seconds pass (any left over are
    /// counted as not measured). Nil when an earlier backup's look-up is still waiting on the disk.
    func measure(deadline: TimeInterval = FilesReadCollector.deadline) async -> FilesRead? {
        let running = state.withLock { state -> Bool in
            state.ended = true
            return state.started
        }
        if running {
            work.signal()
            let finished = self.finished
            // A bounded wait, so this thread ends by itself even when the look-up thread never does.
            _ = await OwnThread.run(named: "restorey.files-read wait", qualityOfService: .utility) {
                finished.wait(timeout: .now() + max(0, deadline)) == .success
            }
        }
        return state.withLock { state -> FilesRead? in
            state.closed = true
            if state.refused { return nil }
            var read = state.read
            read.notMeasured += state.pending.count - state.next + (state.lookingUp ? 1 : 0)
            return read
        }
    }

    private func startThread() {
        let thread = Thread { [self] in
            guard gate.enter() else {
                state.withLock { $0.refused = true }
                finished.signal()
                return
            }
            defer {
                gate.leave()
                finished.signal()
            }
            lookUpUntilEnded()
        }
        thread.name = "restorey.files-read"
        thread.qualityOfService = .utility
        thread.start()
    }

    private func lookUpUntilEnded() {
        while true {
            work.wait()
            while let path = takeNext() {
                let bytes = size(path)
                let stop = state.withLock { state -> Bool in
                    state.lookingUp = false
                    guard !state.closed else { return true }
                    if let bytes {
                        state.read.add(.init(path: path, bytes: bytes), limit: Self.listed)
                    } else {
                        state.read.notFound += 1
                    }
                    return false
                }
                if stop { return }
            }
            // Nothing pending: done once `measure` has been called, otherwise wait for the next path.
            if state.withLock({ $0.ended || $0.closed }) { return }
        }
    }

    /// The next path to look up, or nil when none is pending or `measure` has returned.
    private func takeNext() -> String? {
        state.withLock { state in
            guard !state.closed, state.next < state.pending.count else { return nil }
            defer { state.next += 1 }
            state.lookingUp = true
            return state.pending[state.next]
        }
    }

    /// The file's size, not following a symbolic link (restic stores a link as a link). Nil when it isn't there.
    @Sendable static func lstatSize(_ path: String) -> Int64? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return Int64(info.st_size)
    }
}
