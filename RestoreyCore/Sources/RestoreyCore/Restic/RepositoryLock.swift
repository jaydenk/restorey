import Foundation

/// The lock that stopped a restic command (exit 11), as restic 0.20.0 describes it in its `exit_error`
/// (`internal/repository/lock_file.go`, `alreadyLockedError`; the same words as 0.19.1's `internal/restic/lock.go`; the wording is pinned by `ResticUnhappyPathTests`):
///
///     unable to create lock in backend: repository is already locked by PID 41775 on pepper.local by me (UID 501, GID 20)
///     lock was created at 2026-11-23 21:33:44 (2.022977s ago)
///     storage ID 7df9ccca
///     the `unlock` command can be used to remove stale locks
///
/// An exclusive lock reads "already locked exclusively by PID …".
///
/// Restorey reads it for one thing: whether `restic unlock` may be run. `unlock` removes every lock restic calls
/// stale, and restic calls a lock stale either when it hasn't been refreshed for 30 minutes (a live restic refreshes its
/// lock every 5, and gives up its work if it can't) or when it was made on a machine with this Mac's hostname by a
/// process that isn't running here. The second rule can't tell a dead process on this Mac from a live one on another
/// Mac with the same name (a Mac set up from another's backup keeps its name), so an `unlock` run as routine could
/// remove the lock of a backup or a prune in progress elsewhere. So Restorey runs `unlock` only on evidence: after
/// its own restic died without removing its lock, or when restic itself reports a lock older than the 30 minutes
/// (`isStale`), which is stale whichever machine made it.
public struct RepositoryLock: Sendable, Equatable {
    /// restic's `StaleLockTimeout`: a lock not refreshed for this long is stale, whichever machine holds it.
    public static let resticStaleTimeout: TimeInterval = 30 * 60
    /// Added to it before Restorey acts: the age is restic's own clock against the lock's, and the clocks of two
    /// Macs can differ.
    public static let staleMargin: TimeInterval = 10 * 60

    public var pid: Int
    public var host: String
    public var exclusive: Bool
    /// How long before restic looked the lock was made or last refreshed, in seconds.
    public var age: TimeInterval

    public init(pid: Int, host: String, exclusive: Bool, age: TimeInterval) {
        self.pid = pid
        self.host = host
        self.exclusive = exclusive
        self.age = age
    }

    /// Old enough that no live restic can still hold it: `unlock` is safe.
    public var isStale: Bool { age >= Self.resticStaleTimeout + Self.staleMargin }

    /// The lock in restic's `exit_error` text, or nil when the text isn't that message or any part of it can't be
    /// read: an unreadable message never leads to an `unlock`.
    public static func parse(_ message: String) -> RepositoryLock? {
        guard let holder = message.firstMatch(of: #/already locked (exclusively )?by PID (\d+) on (\S+) by /#),
            let pid = Int(holder.2),
            let created = message.firstMatch(of: #/lock was created at [^\n(]*\(([^\s()]+) ago\)/#),
            let age = goDuration(created.1)
        else { return nil }
        return RepositoryLock(pid: pid, host: String(holder.3), exclusive: holder.1 != nil, age: age)
    }

    /// Seconds in a Go `time.Duration` as `String()` prints it: `2.022977s`, `1m30.5s`, `49h2m3s`, `850ms`,
    /// `1.5µs`. Nil for anything else, a negative one included (a lock from a clock ahead of this Mac's).
    static func goDuration(_ text: some StringProtocol) -> TimeInterval? {
        var rest = Substring(text)
        guard !rest.isEmpty else { return nil }
        var total: TimeInterval = 0
        // Longest unit names first, so "ms" isn't read as minutes.
        let units: [(String, TimeInterval)] = [
            ("ns", 1e-9), ("µs", 1e-6), ("μs", 1e-6), ("us", 1e-6), ("ms", 1e-3), ("h", 3600), ("m", 60), ("s", 1),
        ]
        while !rest.isEmpty {
            let number = rest.prefix { $0.isASCII && ($0.isNumber || $0 == ".") }
            guard !number.isEmpty, let value = Double(number) else { return nil }
            rest = rest.dropFirst(number.count)
            guard let unit = units.first(where: { rest.hasPrefix($0.0) }) else { return nil }
            rest = rest.dropFirst(unit.0.count)
            total += value * unit.1
        }
        return total
    }
}
