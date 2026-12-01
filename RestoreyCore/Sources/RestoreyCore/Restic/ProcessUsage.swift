import Darwin
import Foundation
import Synchronization

/// What one process has used so far, from `proc_pid_rusage` (`RUSAGE_INFO_V4`, `sys/resource.h`): processor time, and
/// what it read from and wrote to disk, which counts real disk transfers and not reads the file cache answered.
public struct ProcessUsage: Sendable, Equatable {
    public var userSeconds: Double
    public var systemSeconds: Double
    public var diskBytesRead: UInt64
    public var diskBytesWritten: UInt64
    /// When the process started (`ri_proc_start_abstime`), which tells it apart from a later process given its pid.
    public var processStart: UInt64

    public init(
        userSeconds: Double, systemSeconds: Double, diskBytesRead: UInt64, diskBytesWritten: UInt64, processStart: UInt64
    ) {
        self.userSeconds = userSeconds
        self.systemSeconds = systemSeconds
        self.diskBytesRead = diskBytesRead
        self.diskBytesWritten = diskBytesWritten
        self.processStart = processStart
    }

    public var processorSeconds: Double { userSeconds + systemSeconds }

    /// Nil when there is no such process or the kernel refuses (another user's process, say). Works only while the
    /// process is alive: once reaped, its usage is gone.
    public static func read(pid: pid_t) -> ProcessUsage? {
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        guard result == 0 else { return nil }
        return ProcessUsage(
            userSeconds: seconds(ticks: info.ri_user_time), systemSeconds: seconds(ticks: info.ri_system_time),
            diskBytesRead: info.ri_diskio_bytesread, diskBytesWritten: info.ri_diskio_byteswritten,
            processStart: info.ri_proc_start_abstime)
    }

    /// The processor times are in Mach absolute-time ticks: nanoseconds on Intel, 125/3 ns each on Apple silicon.
    private static let timebase: mach_timebase_info_data_t = {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        return timebase
    }()

    private static func seconds(ticks: UInt64) -> Double {
        Double(ticks) * Double(timebase.numer) / Double(timebase.denom) / 1_000_000_000
    }
}

/// What a process used, and whether the reading is its last: `complete` when taken at restic's summary, the last line
/// it prints; otherwise an earlier reading, a lower bound, because restic exited and was reaped before the summary's
/// reading could be made (more likely under load, when the drain thread reaches the summary late).
public struct ProcessUsageReading: Sendable, Equatable {
    public var usage: ProcessUsage
    public var complete: Bool

    public init(usage: ProcessUsage, complete: Bool) {
        self.usage = usage
        self.complete = complete
    }
}

/// Keeps the latest usage reading of one running process. `Process` reaps its child as soon as it exits, which discards
/// the usage, so `ResticProcess` reads it as restic's messages arrive: no more than once a second unless `force` (for the
/// summary, which restic prints just before it exits). Readings come from the drain threads, so this is a `Mutex`.
///
/// The first reading (`sampleStart`), taken right after spawn once the kernel confirms the pid is still our child, fixes
/// the process's start time: a later reading with a different one is of another process given the pid since, and is
/// never kept. It is taken before restic has done anything, so on its own it is no figure (`result` is nil).
final class ProcessUsageSampler: Sendable {
    private struct State {
        var latest: ProcessUsage?
        var lastReadAt: Double?
        /// A reading after the one at spawn was kept.
        var readWhileRunning = false
        /// The summary's reading was kept.
        var complete = false
    }

    private let pid: pid_t
    private let read: @Sendable (pid_t) -> ProcessUsage?
    private let now: @Sendable () -> Double
    private let state = Mutex(State())

    static let interval = 1.0

    init(
        pid: pid_t, read: @escaping @Sendable (pid_t) -> ProcessUsage? = { ProcessUsage.read(pid: $0) },
        now: @escaping @Sendable () -> Double = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.pid = pid
        self.read = read
        self.now = now
    }

    /// The reading right after spawn: fixes the start time, and is no figure on its own.
    func sampleStart() {
        guard let reading = read(pid) else { return }
        state.withLock { state in
            if state.latest == nil { state.latest = reading }
        }
    }

    /// A reading for a status line (`force` false: at most once a second) or for the summary (`force` true), which
    /// completes the figure when it is made.
    func sample(force: Bool) {
        let time = now()
        let due = state.withLock { state in
            if !force, let last = state.lastReadAt, time - last < Self.interval { return false }
            state.lastReadAt = time
            return true
        }
        guard due, let reading = read(pid) else { return }
        state.withLock { state in
            if let kept = state.latest {
                // Another process on the pid, or an earlier reading from the other drain thread arriving late.
                guard kept.processStart == reading.processStart, reading.processorSeconds >= kept.processorSeconds
                else { return }
            }
            state.latest = reading
            state.readWhileRunning = true
            if force { state.complete = true }
        }
    }

    var latest: ProcessUsage? { state.withLock { $0.latest } }

    /// The figure for the run log: nil when nothing was read after spawn.
    var result: ProcessUsageReading? {
        state.withLock { state in
            guard state.readWhileRunning, let latest = state.latest else { return nil }
            return ProcessUsageReading(usage: latest, complete: state.complete)
        }
    }
}
