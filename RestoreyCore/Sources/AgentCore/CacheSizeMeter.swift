import Foundation
import RestoreyCore

/// The size of restic's whole cache folder (`--cache-dir`), for Diagnostics. Walking the folder reads the disk, so it
/// is measured on its own, when the agent starts and after a backup's turn of the queue (`PlanRunner.measureCacheSize`),
/// never while a status is built: the status only reads the number stored here (`CachePacks` is allowed to read the
/// disk only on that promise).
public actor CacheSizeMeter {
    /// How long a measurement stands before another is taken.
    static let interval: TimeInterval = 3600

    private let directory: URL
    private let now: @Sendable () -> Date
    private var measuredAt: Date?

    /// The last measurement; nil until one has succeeded. A folder that doesn't exist measures as 0 (restic hasn't
    /// cached anything yet); one that can't be read leaves the earlier figure in place, never 0.
    public private(set) var bytes: Int64?

    public init(directory: URL, now: @escaping @Sendable () -> Date) {
        self.directory = directory
        self.now = now
    }

    /// Measures when none has been taken, the last was an hour or more ago, or `force` says so (after a prune, which
    /// shrinks the cache). A read problem isn't a measurement, so the next call tries again.
    public func measureIfDue(force: Bool = false) {
        let current = now()
        if !force, let measuredAt, current.timeIntervalSince(measuredAt) < Self.interval { return }
        guard let packs = CachePacks.list(directory) else { return }
        // With the backup listings kept beside restic's cache (`IndexStore`): Clear removes both.
        bytes = packs.sizes.values.reduce(0, +) + IndexStore.totalBytes(caches: directory.deletingLastPathComponent())
        measuredAt = current
    }
}
