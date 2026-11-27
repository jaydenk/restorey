import Foundation
import Synchronization

/// Items apps mark as not for backup (product spec §5.7, Task 15c): Time Machine's per-item exclusion attribute,
/// `com.apple.metadata:com_apple_backup_excludeItem` with the value `com.apple.backupd`, which macOS and apps set on
/// rebuildable, constantly rewritten data (`tmutil addexclusion` writes the same). Time Machine, Arq and Backblaze
/// honour it, and so does Restorey, per plan (`Plan.skipsItemsMarkedNotForBackup`, `Plan.backUpAnyway`).
///
/// Upstream restic 0.20.0 knows nothing of the attribute, but Restorey's build does (`patches/restic-0.20.0-restorey.2.patch`):
/// with `RESTIC_BACKUP_SKIP_MARKED=1` it checks every item it walks and rejects one marked `com.apple.backupd`, and
/// never skips a backup's own sources. The "Back up anyway" entries reach it as a NUL-terminated file
/// (`keepFileData`, `RESTIC_BACKUP_MARKED_KEEP_FILE`): an item is kept when an entry is it, is inside it, or is held
/// by it. Each skipped path is appended to a report file (`RESTIC_BACKUP_MARKED_REPORT_FILE`, read back by
/// `reportedPaths`), the top-most items only, as a skipped folder's contents are never reached. Spotlight
/// (`MarkedItemsScan`) is no longer what a backup skips by, so an item it can't see (indexing off, a volume not indexed,
/// a folder on its privacy list) is skipped like any other; it still lists the items for the Folders tab's sheet and
/// count, which `collapse` folds into the outer items.
public enum MarkedNotForBackup {
    /// The extended attribute's name, as `getxattr(2)` takes it.
    public static let attributeName = "com.apple.metadata:com_apple_backup_excludeItem"
    /// The Spotlight query for it (`mdfind "com_apple_backup_excludeItem == 'com.apple.backupd'"`, verified read-only on
    /// macOS 27: 1,145 items in a home folder, the same as `=`). Items with another value (`com.apple.MobileBackup`, set
    /// inside simulator devices for iOS backups) are not Time Machine's flag and are left alone.
    public static let spotlightQuery = #"com_apple_backup_excludeItem == "com.apple.backupd""#
    /// Results after which the Folders tab's scan gives up: a list that long is no use to read.
    public static let resultLimit = 100_000
    /// Seconds after which the Folders tab's scan gives up.
    public static let timeLimit: TimeInterval = 10
    // MARK: Collapse

    /// The marked items a backup skips, as the Folders tab lists and counts them, sorted, with no item inside another
    /// (restic decides for itself as it walks; this is the same rule, worked out from Spotlight's list). Dropped:
    /// - anything not strictly inside one of `sources` (a source itself, or a folder holding one, is the person's own
    ///   choice and is never skipped whole);
    /// - anything that is, or sits under, a literal path in `exclusions` (globs are ignored: they say nothing exact);
    /// - anything that is, or sits under, an entry in `backUpAnyway`, and anything holding such an entry (excluding it
    ///   would exclude the entry);
    /// - duplicates, and anything inside another item that is kept.
    /// Paths are compared as given (only trailing slashes are removed), as Spotlight and restic see them.
    public static func collapse(
        _ marked: [String], sources: [String], exclusions: [String], backUpAnyway: [String]
    ) -> [String] {
        let sources = sources.map(trimmed)
        let excluded = Set(exclusions.compactMap(CloudOnlyScope.unescapedLiteral).map(trimmed))
        let anyway = Set(backUpAnyway.map(trimmed))
        var candidates = Set<String>()
        for path in marked.map(trimmed) where path.hasPrefix("/") && path != "/" {
            guard sources.contains(where: { path != $0 && path.hasPrefix(CloudOnlyScope.directoryPrefix($0)) }),
                !CloudOnlyScope.isExcluded(path, by: excluded),
                !CloudOnlyScope.isExcluded(path, by: anyway),
                !anyway.contains(where: { $0.hasPrefix(CloudOnlyScope.directoryPrefix(path)) })
            else { continue }
            candidates.insert(path)
        }
        return candidates.filter { !hasAncestor($0, in: candidates) }.sorted()
    }

    /// True when a folder above `path` (not `path` itself) is in `set`.
    private static func hasAncestor(_ path: String, in set: Set<String>) -> Bool {
        var current = path
        while let slash = current.lastIndex(of: "/") {
            current = slash == current.startIndex ? "/" : String(current[..<slash])
            if set.contains(current) { return true }
            if current == "/" { return false }
        }
        return false
    }

    /// `path` without trailing slashes ("/" stays).
    static func trimmed(_ path: String) -> String {
        var path = path
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }

    /// The "Back up anyway" file restic reads (`RESTIC_BACKUP_MARKED_KEEP_FILE`): each entry trimmed of trailing slashes,
    /// followed by a NUL, in the given order. NUL-terminated because it is the one byte a path can't hold, so a name
    /// with a newline needs no escaping and nothing is a pattern. Entries must be absolute (the plan's are; restic
    /// fails the backup on one that is not, rather than guess).
    public static func keepFileData(_ backUpAnyway: [String]) -> Data {
        var data = Data()
        for path in backUpAnyway.map(trimmed) {
            data.append(contentsOf: path.utf8)
            data.append(0)
        }
        return data
    }

    /// The paths restic reports skipping (`RESTIC_BACKUP_MARKED_REPORT_FILE`): split at each NUL, empty entries
    /// dropped. A last entry with no NUL after it is dropped too: restic appends each path and its NUL together, so a
    /// partial one is a write cut short (the process was killed), and half a path names something else. Each path
    /// once, in the order first reported: restic's scanner (the second walk, only for the progress totals, left out
    /// with `--no-scan`) applies the same check as the backup's own walk, so with it running every skipped item is
    /// reported twice (seen in the runner's tests, 27 Nov 2026).
    public static func reportedPaths(_ data: Data) -> [String] {
        var paths: [String] = []
        var seen = Set<String>()
        var start = data.startIndex
        for index in data.indices where data[index] == 0 {
            if index > start {
                let path = String(decoding: data[start..<index], as: UTF8.self)
                if seen.insert(path).inserted { paths.append(path) }
            }
            start = data.index(after: index)
        }
        return paths
    }
}

/// Spotlight's answer to `MarkedNotForBackup.spotlightQuery`.
public enum MarkedItemsQuery: Sendable, Equatable {
    /// The paths Spotlight listed. More than the limit asked for means the scan gives up.
    case found([String])
    /// The query couldn't be made or run.
    case failed
}

/// Where marked items are found: Spotlight's index, and the attribute itself. The real one is `SpotlightMarkedItems`;
/// tests inject fakes.
public protocol MarkedItemsFinding: Sendable {
    /// The indexed items carrying the attribute within `scopes` (absolute folders, `mdfind -onlyin`), at most
    /// `limit + 1` of them. Blocks the calling thread.
    func query(scopes: [String], limit: Int) -> MarkedItemsQuery
    /// True when `path` itself (no symlink followed) still carries the attribute. Metadata only: nothing is opened.
    func isMarked(_ path: String) -> Bool
    /// The gate `MarkedItemsScan.offPool` holds while a look at this finder is outstanding. The real finder's is
    /// process-wide (`OneOutstandingGate.spotlight`); each fake has its own, so parallel tests don't meet.
    var gate: OneOutstandingGate { get }
}

/// One look for marked items within a plan's sources, within a bound, for the Folders tab and its sheet: Spotlight's
/// candidates, each checked to still carry the attribute (a stale index entry is dropped). The caller collapses the
/// result for the plan. Backups don't use it: restic checks the attribute itself as it walks.
public struct MarkedItemsScan: Sendable {
    public enum Result: Sendable, Equatable {
        /// The verified items, in Spotlight's order; empty is none (or none Spotlight could see).
        case found([String])
        /// Too many results, too slow, or the query failed: the Folders tab shows its line without a count.
        case gaveUp(GiveUp)
        /// An earlier look is still outstanding past its deadline (Spotlight seems hung), so none was started: treated
        /// like `gaveUp`.
        case busy
    }

    /// Why a look gave up.
    public enum GiveUp: Sendable, Equatable {
        /// Spotlight couldn't make or run the query.
        case queryFailed
        /// More than the limit (`MarkedNotForBackup.resultLimit`).
        case tooMany
        /// The time limit passed, in the query or while checking what it found.
        case outOfTime
    }

    public var finder: any MarkedItemsFinding
    public var limit: Int
    /// True once the time limit has passed; asked before checking candidates, and every 256 of them.
    public var isOutOfTime: @Sendable () -> Bool

    public init(finder: any MarkedItemsFinding, limit: Int, isOutOfTime: @escaping @Sendable () -> Bool) {
        self.finder = finder
        self.limit = limit
        self.isOutOfTime = isOutOfTime
    }

    /// Blocks the calling thread: call it off the cooperative pool (`offPool`).
    public func run(sources: [String]) -> Result {
        var seen = Set<String>()
        let scopes = sources.map(MarkedNotForBackup.trimmed).filter { seen.insert($0).inserted }
        guard !scopes.isEmpty else { return .found([]) }
        guard case .found(let candidates) = finder.query(scopes: scopes, limit: limit) else { return .gaveUp(.queryFailed) }
        guard candidates.count <= limit else { return .gaveUp(.tooMany) }
        var verified: [String] = []
        for (index, path) in candidates.enumerated() {
            if index % 256 == 0, isOutOfTime() { return .gaveUp(.outOfTime) }
            if finder.isMarked(path) { verified.append(path) }
        }
        return .found(verified)
    }

    /// Runs the scan on a thread of its own (the synchronous Spotlight query blocks it, so it stays off the
    /// cooperative pool) and returns its result, or `.gaveUp(.outOfTime)` at `deadline` seconds, whichever comes first. A
    /// synchronous `MDQueryExecute` can't be cut short from outside (an `MDQueryStop` from a run-loop timer on its own
    /// thread didn't end it early, tested on macOS 27), so a query still running at the deadline finishes on its own
    /// thread later and its result is discarded; it touches nothing but its own locals.
    ///
    /// The finder's `gate` keeps it to one outstanding look: while another is outstanding and within its deadline this
    /// waits for it (polling, within this look's own deadline); when the outstanding one is past its deadline, or this
    /// look's deadline passes or its task is cancelled while waiting, it returns `.busy` without starting a thread.
    public static func offPool(
        finder: any MarkedItemsFinding, sources: [String], limit: Int = MarkedNotForBackup.resultLimit,
        deadline: TimeInterval = MarkedNotForBackup.timeLimit
    ) async -> Result {
        let end = ContinuousClock.now.advanced(by: .seconds(deadline))
        let gate = finder.gate
        guard await gate.enter(until: end) else { return .busy }
        let scan = MarkedItemsScan(finder: finder, limit: limit, isOutOfTime: { ContinuousClock.now >= end })
        let remaining = max(0, ContinuousClock.now.duration(to: end) / .seconds(1))
        // The deadline has a thread of its own too (`OwnThread`): one on a GCD global queue waited for a free thread,
        // so on a busy few-core Mac it didn't bound the query at all (task 18).
        return await OwnThread.run(
            named: "Restorey marked-items scan", qualityOfService: .utility, deadline: remaining, orElse: .gaveUp(.outOfTime)
        ) {
            let result = scan.run(sources: sources)
            // Only when the query has really returned: a timed-out look keeps the gate until then.
            gate.leave()
            return result
        }
    }
}

/// The Folders tab's sheet: each outer marked item with a "Back up anyway" checkbox, and the count its line shows. The
/// same rule restic applies as it walks (`MarkedNotForBackup.collapse`), so the sheet lists what a backup would skip.
public enum MarkedItemsList {
    public struct Row: Sendable, Equatable, Identifiable {
        public var path: String
        /// `~` for the home folder.
        public var display: String
        /// The person chose to back it up (it, or a folder above it, is in `backUpAnyway`).
        public var backedUpAnyway: Bool
        /// An entry for a folder above it is what backs it up: unticking this row can't change that (the entry covers
        /// other items too), so the sheet disables its checkbox. Only an entry the sheet didn't make can do this.
        public var coveredByEntryAbove: Bool
        public var id: String { path }

        public init(path: String, display: String, backedUpAnyway: Bool, coveredByEntryAbove: Bool) {
            self.path = path
            self.display = display
            self.backedUpAnyway = backedUpAnyway
            self.coveredByEntryAbove = coveredByEntryAbove
        }
    }

    /// The marked items as they collapse with no "Back up anyway" entries, so a ticked item stays listed (and the
    /// items inside it stay folded into it); each is ticked when the plan's entries keep it out of the skipped list.
    public static func rows(
        verified: [String], sources: [String], exclusions: [String], backUpAnyway: [String], home: URL
    ) -> [Row] {
        let skipped = Set(MarkedNotForBackup.collapse(
            verified, sources: sources, exclusions: exclusions, backUpAnyway: backUpAnyway))
        let entries = backUpAnyway.map(MarkedNotForBackup.trimmed)
        return MarkedNotForBackup.collapse(verified, sources: sources, exclusions: exclusions, backUpAnyway: []).map { path in
            Row(
                path: path, display: MarkedNotForBackupText.displayPath(path, home: home),
                backedUpAnyway: !skipped.contains(path),
                coveredByEntryAbove: entries.contains { $0 != path && path.hasPrefix(CloudOnlyScope.directoryPrefix($0)) })
        }
    }

    /// How many items a backup would skip: what restic reports, and the agent records, for the items Spotlight can see.
    public static func skippedCount(verified: [String], sources: [String], exclusions: [String], backUpAnyway: [String]) -> Int {
        MarkedNotForBackup.collapse(verified, sources: sources, exclusions: exclusions, backUpAnyway: backUpAnyway).count
    }

    /// `entries` with `path` ticked (added once) or unticked: then the entry for the path and any inside it go. An
    /// entry above it stays (it covers other items too); such a row is `coveredByEntryAbove` and can't be unticked.
    public static func settingBackUpAnyway(_ on: Bool, for path: String, in entries: [String]) -> [String] {
        if on { return entries.contains(path) ? entries : entries + [path] }
        let inside = CloudOnlyScope.directoryPrefix(path)
        return entries.filter { entry in
            let trimmed = MarkedNotForBackup.trimmed(entry)
            return trimmed != path && !trimmed.hasPrefix(inside)
        }
    }
}

/// The words for items apps mark as not for backup, in the Folders tab, its sheet and a backup's run log. Information,
/// never a warning.
public enum MarkedNotForBackupText {
    static let items = "items apps mark as not for backup"
    /// Paths `skippedLogLine` names before it only counts the rest.
    static let loggedPathLimit = 10

    /// The run log's line for the items restic reported skipping: "Skipped 3 items apps mark as not for backup:
    /// ~/Library/Caches/x, …" ("1 item"), the first ten paths with the home folder as `~`, then ", and N more". Nil
    /// when none were skipped.
    public static func skippedLogLine(_ paths: [String], home: URL) -> String? {
        guard !paths.isEmpty else { return nil }
        let what = paths.count == 1 ? "1 item apps mark as not for backup" : "\(paths.count) \(items)"
        var line = "Skipped \(what): "
            + paths.prefix(loggedPathLimit).map { displayPath($0, home: home) }.joined(separator: ", ")
        if paths.count > loggedPathLimit { line += ", and \(paths.count - loggedPathLimit) more" }
        return line
    }

    /// "Also skipped: 1,145 items apps mark as not for backup" ("1 item"), the count grouped for `locale`; without a
    /// count (still checking, or the look gave up) or with none found, the same words without a number. When the plan
    /// doesn't skip them: "Items apps mark as not for backup are included".
    public static func line(count: Int?, skips: Bool, locale: Locale) -> String {
        guard skips else { return "Items apps mark as not for backup are included" }
        switch count {
        case nil: return "Also skipped: \(items)"
        case 0?: return "Also skipped: \(items) (none found)"
        case 1?: return "Also skipped: 1 item apps mark as not for backup"
        case let count?: return "Also skipped: \(count.formatted(.number.locale(locale))) \(items)"
        }
    }

    /// Under the Folders tab's line and above the sheet's list when the app lacks Full Disk Access (the agent's last
    /// probe): the app reads the attribute itself, and can't in protected folders, so those items drop out of its
    /// list. Backups are unaffected (the agent checks for itself). Nil with access.
    public static func incompleteNote(fullDiskAccessMissing: Bool) -> String? {
        fullDiskAccessMissing ? "This list may be incomplete until Restorey has Full Disk Access." : nil
    }

    /// `path` with the home folder shown as `~`.
    public static func displayPath(_ path: String, home: URL) -> String {
        let h = MarkedNotForBackup.trimmed(home.path)
        if path == h { return "~" }
        if path.hasPrefix(h + "/") { return "~" + path.dropFirst(h.count) }
        return path
    }
}
