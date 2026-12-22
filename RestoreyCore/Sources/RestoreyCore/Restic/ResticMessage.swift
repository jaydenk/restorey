import Foundation

/// One line of restic's `--json` output, as the process supervisor sees it.
///
/// Which stream carries which message (captured from restic 0.19.1, see the fixtures; unchanged in 0.20.0):
/// `status`, `summary` (backup and check) and `verbose_status` arrive on stdout; `error` and
/// `exit_error` arrive on stderr. The parser does not care which stream a line came from.
public enum ResticMessage: Sendable, Equatable {
    case status(BackupStatus)
    /// A backup summary, from `backup --json`.
    case summary(BackupSummary)
    /// A restore's progress (`restic restore --json`): a `status` carrying a restore's own count. Its first lines,
    /// before anything is restored, carry only the totals and arrive as `.status` with nothing done.
    case restoreStatus(RestoreStatus)
    /// A restore's `summary`. One that restored nothing has no keys at all and arrives as `.unparseable`.
    case restoreSummary(RestoreSummary)
    case error(ResticItemError)
    case exitError(code: Int, message: String)
    /// A `check --json` summary. Its shape differs from the backup summary: see `ResticMessageParser`.
    case checkSummary(CheckSummary)
    /// One file or folder a backup finished with, printed by `backup --json --verbose` (Task 16d). Nil when the line
    /// couldn't be read: it is still a verbose line, so it is never written to a run log. An unchanged item is
    /// normally dropped before parsing (`isUnchangedVerboseLine`).
    case verboseStatus(VerboseItem?)
    /// A well-formed message of a type this version does not model, for example `initialized`.
    case unknown(type: String)
    /// Not JSON, truncated, not an object, or a known type whose fields do not fit. The line is kept
    /// so the supervisor can still write it to the run log.
    case unparseable(String)
}

/// Progress of a running backup (`message_type: "status"`). Restic omits fields that are zero or not
/// yet known (for example `seconds_remaining` and `seconds_elapsed`), so only absence is tolerated.
/// The parser reads restic's snake_case keys itself; the synthesised `Codable` (camelCase keys) is the
/// agent's own wire format, used in `PlanPhase.running` over XPC.
public struct BackupStatus: Codable, Sendable, Equatable {
    public var percentDone: Double
    public var totalFiles: Int
    public var filesDone: Int
    public var totalBytes: Int
    public var bytesDone: Int
    public var secondsRemaining: Int?
    public var errorCount: Int
    public var currentFiles: [String]
    /// restic has finished counting what there is to back up (its `verbose_status` `scan_finished` line, Task 16e).
    /// restic counts while it backs up, so until then `totalFiles`, `totalBytes` and so `percentDone` only grow and
    /// say nothing about how far through the backup is. Not part of a `status` message: the progress feed sets it
    /// from the scan's own line. False when no such line has arrived (an agent from before it, or restic told to
    /// print less).
    public var scanFinished: Bool
    /// restic's own seconds since the backup started (`seconds_elapsed`), which the run log's five-minute lines go by
    /// (`BackupTimeline`). Nil when restic leaves it out (its first status can).
    public var secondsElapsed: Int?
    /// What this backup has added to the repository so far, compressed and encrypted: files and folder listings
    /// (`BiggestAdditionsCollector.bytesAdded`). Not part of restic's `status` message: the progress feed sets it. Nil
    /// from an agent that predates it.
    public var bytesAdded: Int64?

    public init(
        percentDone: Double = 0, totalFiles: Int = 0, filesDone: Int = 0, totalBytes: Int = 0,
        bytesDone: Int = 0, secondsRemaining: Int? = nil, errorCount: Int = 0, currentFiles: [String] = [],
        scanFinished: Bool = false, secondsElapsed: Int? = nil, bytesAdded: Int64? = nil
    ) {
        self.percentDone = percentDone
        self.totalFiles = totalFiles
        self.filesDone = filesDone
        self.totalBytes = totalBytes
        self.bytesDone = bytesDone
        self.secondsRemaining = secondsRemaining
        self.errorCount = errorCount
        self.currentFiles = currentFiles
        self.scanFinished = scanFinished
        self.secondsElapsed = secondsElapsed
        self.bytesAdded = bytesAdded
    }

    private enum CodingKeys: String, CodingKey {
        case percentDone, totalFiles, filesDone, totalBytes, bytesDone, secondsRemaining, errorCount, currentFiles
        case scanFinished, secondsElapsed, bytesAdded
    }

    /// Spelled out only so `scanFinished`, `secondsElapsed` and `bytesAdded` may be missing: an agent from before them
    /// sends none.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            percentDone: try c.decode(Double.self, forKey: .percentDone), totalFiles: try c.decode(Int.self, forKey: .totalFiles),
            filesDone: try c.decode(Int.self, forKey: .filesDone), totalBytes: try c.decode(Int.self, forKey: .totalBytes),
            bytesDone: try c.decode(Int.self, forKey: .bytesDone),
            secondsRemaining: try c.decodeIfPresent(Int.self, forKey: .secondsRemaining),
            errorCount: try c.decode(Int.self, forKey: .errorCount),
            currentFiles: try c.decode([String].self, forKey: .currentFiles),
            scanFinished: try c.decodeIfPresent(Bool.self, forKey: .scanFinished) ?? false,
            secondsElapsed: try c.decodeIfPresent(Int.self, forKey: .secondsElapsed),
            bytesAdded: try c.decodeIfPresent(Int64.self, forKey: .bytesAdded))
    }
}

extension BackupStatus {
    /// This status with its totals, percentage and time left worked out from `estimate`, what the plan's last
    /// complete backup held, for a backup run with `--no-scan` (`ResticContext.backupEstimate`): restic then reports
    /// only what it has done so far (`percent_done` 0, no totals). `elapsed` is the seconds since the backup started.
    ///
    /// Marked `scanFinished`, since the totals are as final as they will get. Once the backup has done more than the
    /// estimate (folders were added since), the estimate says nothing: the status goes back to no totals and
    /// `scanFinished` false, so the app shows the count so far rather than a bar stuck at 100%.
    public func estimated(against estimate: BackupSize, elapsed: TimeInterval) -> BackupStatus {
        var status = self
        guard estimate.files > 0, estimate.bytes > 0, filesDone <= estimate.files, bytesDone <= estimate.bytes else {
            status.scanFinished = false
            return status
        }
        status.totalFiles = estimate.files
        status.totalBytes = estimate.bytes
        status.percentDone = Double(bytesDone) / Double(estimate.bytes)
        status.scanFinished = true
        if bytesDone > 0, elapsed > 0 {
            status.secondsRemaining = Int((elapsed * Double(estimate.bytes - bytesDone) / Double(bytesDone)).rounded())
        }
        return status
    }
}

/// The result of a backup (`message_type: "summary"` with `files_new`). Persisted in run records, so
/// the JSON keys are restic's own names. Counts a restic version omits decode as 0 rather than
/// failing: a malformed summary on a run that exited 0 would otherwise look like "no summary".
/// `snapshotID` is nil when `--skip-if-unchanged` skipped the snapshot.
public struct BackupSummary: Codable, Sendable, Equatable {
    public var filesNew: Int
    public var filesChanged: Int
    public var filesUnmodified: Int
    public var dataAdded: Int
    public var dataAddedPacked: Int
    public var totalFilesProcessed: Int
    public var totalBytesProcessed: Int
    /// Tree blobs (folder listings) restic wrote for this backup (`tree_blobs`); 0 when the summary has none.
    public var treeBlobs: Int
    /// Seconds.
    public var totalDuration: Double
    public var backupStart: Date?
    public var backupEnd: Date?
    public var snapshotID: String?

    public init(
        filesNew: Int = 0, filesChanged: Int = 0, filesUnmodified: Int = 0, dataAdded: Int = 0,
        dataAddedPacked: Int = 0, totalFilesProcessed: Int = 0, totalBytesProcessed: Int = 0,
        treeBlobs: Int = 0, totalDuration: Double = 0, backupStart: Date? = nil, backupEnd: Date? = nil, snapshotID: String? = nil
    ) {
        self.filesNew = filesNew
        self.filesChanged = filesChanged
        self.filesUnmodified = filesUnmodified
        self.dataAdded = dataAdded
        self.dataAddedPacked = dataAddedPacked
        self.totalFilesProcessed = totalFilesProcessed
        self.totalBytesProcessed = totalBytesProcessed
        self.treeBlobs = treeBlobs
        self.totalDuration = totalDuration
        self.backupStart = backupStart
        self.backupEnd = backupEnd
        self.snapshotID = snapshotID
    }

    private enum CodingKeys: String, CodingKey {
        case filesNew = "files_new"
        case filesChanged = "files_changed"
        case filesUnmodified = "files_unmodified"
        case dataAdded = "data_added"
        case dataAddedPacked = "data_added_packed"
        case totalFilesProcessed = "total_files_processed"
        case totalBytesProcessed = "total_bytes_processed"
        case treeBlobs = "tree_blobs"
        case totalDuration = "total_duration"
        case backupStart = "backup_start"
        case backupEnd = "backup_end"
        case snapshotID = "snapshot_id"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        filesNew = try c.decodeIfPresent(Int.self, forKey: .filesNew) ?? 0
        filesChanged = try c.decodeIfPresent(Int.self, forKey: .filesChanged) ?? 0
        filesUnmodified = try c.decodeIfPresent(Int.self, forKey: .filesUnmodified) ?? 0
        dataAdded = try c.decodeIfPresent(Int.self, forKey: .dataAdded) ?? 0
        dataAddedPacked = try c.decodeIfPresent(Int.self, forKey: .dataAddedPacked) ?? 0
        totalFilesProcessed = try c.decodeIfPresent(Int.self, forKey: .totalFilesProcessed) ?? 0
        totalBytesProcessed = try c.decodeIfPresent(Int.self, forKey: .totalBytesProcessed) ?? 0
        treeBlobs = try c.decodeIfPresent(Int.self, forKey: .treeBlobs) ?? 0
        totalDuration = try c.decodeIfPresent(Double.self, forKey: .totalDuration) ?? 0
        // A malformed timestamp must not discard the counts and snapshot ID.
        backupStart = try? c.decodeIfPresent(Date.self, forKey: .backupStart)
        backupEnd = try? c.decodeIfPresent(Date.self, forKey: .backupEnd)
        snapshotID = try c.decodeIfPresent(String.self, forKey: .snapshotID)
    }
}

/// The result of `check --json`: `{"message_type":"summary","num_errors":0,"broken_packs":null,
/// "suggest_repair_index":false,"suggest_prune":false}`.
/// A restore's progress, from a `status` line of `restic restore --json`. restic leaves out a count that is zero, so
/// a missing key reads as 0. Its counts are of items: folders are among them.
public struct RestoreStatus: Codable, Sendable, Equatable {
    public var percentDone: Double
    public var totalFiles: Int
    public var filesRestored: Int
    public var totalBytes: Int
    public var bytesRestored: Int
    public var secondsElapsed: Int?

    public init(
        percentDone: Double, totalFiles: Int, filesRestored: Int, totalBytes: Int, bytesRestored: Int,
        secondsElapsed: Int? = nil
    ) {
        self.percentDone = percentDone
        self.totalFiles = totalFiles
        self.filesRestored = filesRestored
        self.totalBytes = totalBytes
        self.bytesRestored = bytesRestored
        self.secondsElapsed = secondsElapsed
    }

    private enum CodingKeys: String, CodingKey {
        case percentDone = "percent_done", totalFiles = "total_files", filesRestored = "files_restored"
        case totalBytes = "total_bytes", bytesRestored = "bytes_restored", secondsElapsed = "seconds_elapsed"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        percentDone = try c.decodeIfPresent(Double.self, forKey: .percentDone) ?? 0
        totalFiles = try c.decodeIfPresent(Int.self, forKey: .totalFiles) ?? 0
        filesRestored = try c.decodeIfPresent(Int.self, forKey: .filesRestored) ?? 0
        totalBytes = try c.decodeIfPresent(Int.self, forKey: .totalBytes) ?? 0
        bytesRestored = try c.decodeIfPresent(Int.self, forKey: .bytesRestored) ?? 0
        secondsElapsed = try c.decodeIfPresent(Int.self, forKey: .secondsElapsed)
    }
}

/// A restore's `summary` line. A missing key reads as 0, as for `RestoreStatus`.
public struct RestoreSummary: Codable, Sendable, Equatable {
    public var totalFiles: Int
    public var filesRestored: Int
    /// Left alone because of the overwrite setting. Restorey restores into a new folder, so always 0.
    public var filesSkipped: Int
    public var totalBytes: Int
    public var bytesRestored: Int

    public init(totalFiles: Int, filesRestored: Int, filesSkipped: Int, totalBytes: Int, bytesRestored: Int) {
        self.totalFiles = totalFiles
        self.filesRestored = filesRestored
        self.filesSkipped = filesSkipped
        self.totalBytes = totalBytes
        self.bytesRestored = bytesRestored
    }

    private enum CodingKeys: String, CodingKey {
        case totalFiles = "total_files", filesRestored = "files_restored", filesSkipped = "files_skipped"
        case totalBytes = "total_bytes", bytesRestored = "bytes_restored"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        totalFiles = try c.decodeIfPresent(Int.self, forKey: .totalFiles) ?? 0
        filesRestored = try c.decodeIfPresent(Int.self, forKey: .filesRestored) ?? 0
        filesSkipped = try c.decodeIfPresent(Int.self, forKey: .filesSkipped) ?? 0
        totalBytes = try c.decodeIfPresent(Int.self, forKey: .totalBytes) ?? 0
        bytesRestored = try c.decodeIfPresent(Int.self, forKey: .bytesRestored) ?? 0
    }
}

public struct CheckSummary: Sendable, Equatable {
    public var numErrors: Int
    /// Pack IDs, null when none are broken.
    public var brokenPacks: [String]?
    public var suggestRepairIndex: Bool
    public var suggestPrune: Bool

    public init(numErrors: Int, brokenPacks: [String]?, suggestRepairIndex: Bool, suggestPrune: Bool) {
        self.numErrors = numErrors
        self.brokenPacks = brokenPacks
        self.suggestRepairIndex = suggestRepairIndex
        self.suggestPrune = suggestPrune
    }
}

/// The result of `stats --mode raw-data --json` (Ruling P2-9). restic 0.20.0 prints one object with no
/// `message_type`: `{"total_size":62620,"total_uncompressed_size":65889,"compression_ratio":1.05,
/// "compression_progress":100,"compression_space_saving":4.96,"total_blob_count":12,"snapshots_count":3}`.
/// `total_size` is the stored (compressed) size of the blobs the snapshots reference. It leaves out packs
/// no snapshot references (until a prune removes them), the index and other overhead, so the provider's
/// figure is somewhat larger.
public struct StatsSummary: Sendable, Equatable {
    /// Bytes.
    public var totalSize: Int64

    public init(totalSize: Int64) {
        self.totalSize = totalSize
    }

    /// True for the line that carries the result. The stream parser keeps it as `.unparseable`, because it
    /// has no `message_type`.
    public static func isStats(_ line: String) -> Bool {
        line.hasPrefix("{") && line.contains(#""total_size""#)
    }

    /// Throws unless `line` is a stats object with an integer `total_size`.
    public static func parse(_ line: String) throws -> StatsSummary {
        StatsSummary(totalSize: try JSONDecoder().decode(Wire.self, from: Data(line.utf8)).totalSize)
    }

    private struct Wire: Decodable {
        let totalSize: Int64
        private enum CodingKeys: String, CodingKey { case totalSize = "total_size" }
    }
}

/// One group of `forget --json`'s reply, reduced to what a run log needs. restic 0.20.0 prints the whole
/// reply as one JSON array, each group carrying every kept and removed snapshot in full and a reason per
/// kept one (about 2.35 KB per kept snapshot), which a run log kept 400 days doesn't need.
public struct ForgetGroup: Sendable, Equatable {
    public var host: String?
    public var paths: [String]
    public var tags: [String]
    public var kept: Int
    /// Short snapshot IDs, in restic's order.
    public var removedIDs: [String]

    public init(host: String?, paths: [String], tags: [String], kept: Int, removedIDs: [String]) {
        self.host = host
        self.paths = paths
        self.tags = tags
        self.kept = kept
        self.removedIDs = removedIDs
    }

    /// The group's run log line: `Group host mac, paths /a, tags restorey:…: kept 3, removed 2 (1a2b3c4d,
    /// 5e6f7a8b)`, or `… would remove 2 (…)` for a dry run. Parts the grouping doesn't have are left out,
    /// and so are the brackets when nothing was removed.
    public func summary(dryRun: Bool = false) -> String {
        var key: [String] = []
        if let host { key.append("host \(host)") }
        if !paths.isEmpty { key.append("paths \(paths.joined(separator: ", "))") }
        if !tags.isEmpty { key.append("tags \(tags.joined(separator: ", "))") }
        let group = key.isEmpty ? "Group" : "Group \(key.joined(separator: ", "))"
        let removed = removedIDs.isEmpty ? "" : " (\(removedIDs.joined(separator: ", ")))"
        return "\(group): kept \(kept), \(dryRun ? "would remove" : "removed") \(removedIDs.count)\(removed)"
    }
}

/// Reads `forget --json`'s reply (one JSON array on one line, on stdout) into its groups.
public enum ForgetReport {
    /// True for the line that carries the reply; restic prints nothing else starting with `[`.
    public static func isReport(_ line: String) -> Bool { line.hasPrefix("[") }

    /// Throws when `line` is not a forget reply.
    public static func groups(from line: String) throws -> [ForgetGroup] {
        try JSONDecoder().decode([Group].self, from: Data(line.utf8)).map { group in
            ForgetGroup(
                host: group.host, paths: group.paths ?? [], tags: group.tags ?? [], kept: group.keep?.count ?? 0,
                removedIDs: (group.remove ?? []).map(\.shortID))
        }
    }

    private struct Group: Decodable {
        let host: String?
        let paths: [String]?
        let tags: [String]?
        let keep: [Snapshot]?
        let remove: [Snapshot]?
    }

    private struct Snapshot: Decodable {
        let id: String
        /// restic's own short form; cut from `id` the same way (eight characters) when it is missing.
        let short: String?
        var shortID: String { short ?? String(id.prefix(8)) }
        private enum CodingKeys: String, CodingKey { case id, short = "short_id" }
    }
}

/// One `verbose_status` line of `backup --json --verbose` (Task 16d), reduced to what the biggest additions need.
/// restic 0.20.0 (`internal/ui/backup/json.go`, `CompleteItem`) prints one per file and folder it finishes, every
/// field always present (no `omitempty`), in this order: `{"message_type":"verbose_status","action":"new",
/// "item":"/a/b","duration":0.1,"data_size":5,"data_size_in_repo":90,"metadata_size":0,"metadata_size_in_repo":0,
/// "total_files":0}`. `action` is `new`, `modified` or `unchanged`, and `scan_finished` once (with an empty item); a
/// folder's item ends in "/" and its `data_size_in_repo` is 0: restic's tree saver (`internal/archiver/tree_saver.go`)
/// fills only the tree fields, so a folder's `metadata_size_in_repo` is its own tree (its listing of what it holds)
/// and never its files' data. An unchanged item's sizes are all 0 (`dir unchanged` prints none).
public struct VerboseItem: Sendable, Equatable {
    public var action: String
    public var item: String
    /// Bytes this item's new data took in the repository, after compression and encryption.
    public var dataSizeInRepo: Int64
    /// Bytes a new or modified folder's own new tree took in the repository, after compression and encryption
    /// (Task 16f); 0 for a file.
    public var metadataSizeInRepo: Int64
    /// What restic counted, on its `scan_finished` line only; nil on every other.
    public var scan: ScanTotals?

    public init(
        action: String, item: String, dataSizeInRepo: Int64, metadataSizeInRepo: Int64 = 0, scan: ScanTotals? = nil
    ) {
        self.action = action
        self.item = item
        self.dataSizeInRepo = dataSizeInRepo
        self.metadataSizeInRepo = metadataSizeInRepo
        self.scan = scan
    }

    /// restic has finished counting what there is to back up (`ReportTotal`: action `scan_finished`, an empty item).
    /// The status messages' totals are final from here on (Task 16e).
    public var isScanFinished: Bool { action == "scan_finished" }

    /// A file (not a folder) restic stored new data for.
    public var isAddedFile: Bool {
        isNewOrModified && !item.isEmpty && !item.hasSuffix("/") && dataSizeInRepo > 0
    }

    /// A folder whose listing restic stored anew (Task 16f).
    public var isAddedFolder: Bool {
        isNewOrModified && item.hasSuffix("/") && metadataSizeInRepo > 0
    }

    private var isNewOrModified: Bool { action == "new" || action == "modified" }
}

/// What restic's scanner counted before it finished (`ReportTotal`, `internal/ui/backup/json.go`, restic 0.20.0):
/// `seconds` is its `duration` from the backup's start, `files` its `total_files`, `bytes` its `data_size`.
public struct ScanTotals: Sendable, Equatable {
    public var seconds: Double
    public var files: Int
    public var bytes: Int64

    public init(seconds: Double, files: Int, bytes: Int64) {
        self.seconds = seconds
        self.files = files
        self.bytes = bytes
    }
}

/// A non-fatal problem reported on stderr. During a backup it names the file (`during` and `item`
/// are set). `check` reports a flat message with neither.
public struct ResticItemError: Sendable, Equatable {
    public var message: String
    public var during: String?
    public var item: String?

    public init(message: String, during: String? = nil, item: String? = nil) {
        self.message = message
        self.during = during
        self.item = item
    }
}

public enum ResticMessageParser {
    /// Parses one line. Never throws or traps: anything that is not a recognisable message is
    /// returned as `.unparseable` or `.unknown`.
    ///
    /// Telling the two `summary` messages apart: a summary carrying any backup marker (`files_new`,
    /// `snapshot_id`, `total_files_processed`, `data_added`) is a backup summary, even if `num_errors`
    /// is also present. Only a summary with `num_errors` and no backup marker is a check summary.
    /// A summary with neither, or with a `num_errors` that is not an integer and no backup marker,
    /// is `.unparseable`: it is never turned into an all-zero backup summary.
    public static func parse(_ line: String) -> ResticMessage {
        // A backup at verbosity 2 prints one of these per file, millions on a home folder, so they skip the decoder.
        if line.utf8.starts(with: verbosePrefix) {
            switch VerboseLineReader.read(line) {
            // restic's one `scan_finished` line goes through the decoder too, for the totals the fast reader skips.
            case .item(let item) where item.isScanFinished: return .verboseStatus(verboseItemDecoded(Data(line.utf8)) ?? item)
            case .item(let item): return .verboseStatus(item)
            case .malformed: return .verboseStatus(nil)
            case .otherLayout: return .verboseStatus(verboseItemDecoded(Data(line.utf8)))
            }
        }
        let data = Data(line.utf8)
        guard let probe = try? decoder.decode(Probe.self, from: data) else { return .unparseable(line) }
        do {
            switch probe.messageType {
            case "status":
                if probe.hasRestoreMarker { return .restoreStatus(try decoder.decode(RestoreStatus.self, from: data)) }
                return .status(try decoder.decode(StatusWire.self, from: data).value)
            case "summary":
                if !probe.hasBackupMarker, probe.hasRestoreMarker || probe.hasTotalFiles {
                    return .restoreSummary(try decoder.decode(RestoreSummary.self, from: data))
                }
                if probe.hasBackupMarker {
                    return .summary(try decoder.decode(BackupSummary.self, from: data))
                }
                if probe.hasNumErrors {
                    return .checkSummary(try decoder.decode(CheckSummaryWire.self, from: data).value)
                }
                return .unparseable(line)
            case "error":
                return .error(try decoder.decode(ErrorWire.self, from: data).value)
            case "exit_error":
                let wire = try decoder.decode(ExitErrorWire.self, from: data)
                return .exitError(code: wire.code, message: wire.message)
            case "verbose_status":
                return .verboseStatus(verboseItemDecoded(data))
            case let other:
                return .unknown(type: other)
            }
        } catch {
            return .unparseable(line)
        }
    }

    // MARK: Verbose lines

    /// How restic 0.19.1 and 0.20.0 start every verbose line (Go's encoder writes a struct's fields in order).
    static let verbosePrefix = Array(#"{"message_type":"verbose_status","#.utf8)
    /// How it starts an unchanged item's line: the comma ends the action, so `"unchangedish"` doesn't match.
    static let unchangedPrefix = Array(#"{"message_type":"verbose_status","action":"unchanged","#.utf8)

    /// True for an unchanged item's line, checked on the raw bytes before anything is decoded: most of a backup's
    /// verbose lines are these, and they say nothing about what was added (Task 16d). A line in another layout
    /// isn't matched; it is parsed instead, and the collector ignores it all the same.
    public static func isUnchangedVerboseLine(_ bytes: ArraySlice<UInt8>) -> Bool {
        hasPrefix(bytes, unchangedPrefix)
    }

    /// How restic 0.20.0 starts the line for an item a backup leaves out (`VerboseExclude`, `internal/ui/backup/json.go`).
    static let excludedItemPrefix = Array(#"{"message_type":"excluded_item","#.utf8)

    /// True for a line `ResticProcess` drops before decoding: an unchanged item's, or an excluded item's (restic 0.20.0
    /// prints one for everything a backup leaves out, at verbosity 2). Neither says anything the app keeps.
    public static func isDroppedLine(_ bytes: ArraySlice<UInt8>) -> Bool {
        isUnchangedVerboseLine(bytes) || hasPrefix(bytes, excludedItemPrefix)
    }

    private static func hasPrefix(_ bytes: ArraySlice<UInt8>, _ prefix: [UInt8]) -> Bool {
        guard bytes.count >= prefix.count else { return false }
        return bytes.withUnsafeBytes { line in
            prefix.withUnsafeBytes { memcmp(line.baseAddress!, $0.baseAddress!, prefix.count) == 0 }
        }
    }

    /// The decoder's reading of a verbose line, for one the fast reader declined. Nil when its fields don't fit.
    private static func verboseItemDecoded(_ data: Data) -> VerboseItem? {
        guard let wire = try? decoder.decode(VerboseWire.self, from: data), wire.dataSizeInRepo >= 0,
            (wire.metadataSizeInRepo ?? 0) >= 0
        else { return nil }
        var scan: ScanTotals?
        if wire.action == "scan_finished", let seconds = wire.duration, let files = wire.totalFiles,
            let bytes = wire.dataSize, seconds >= 0, files >= 0, bytes >= 0
        {
            scan = ScanTotals(seconds: seconds, files: files, bytes: bytes)
        }
        return VerboseItem(
            action: wire.action, item: wire.item, dataSizeInRepo: wire.dataSizeInRepo,
            metadataSizeInRepo: wire.metadataSizeInRepo ?? 0, scan: scan)
    }

    private struct VerboseWire: Decodable {
        let action: String
        let item: String
        let dataSizeInRepo: Int64
        let metadataSizeInRepo: Int64?
        let duration: Double?
        let totalFiles: Int?
        let dataSize: Int64?
        private enum CodingKeys: String, CodingKey {
            case action, item, dataSizeInRepo = "data_size_in_repo", metadataSizeInRepo = "metadata_size_in_repo"
            case duration, totalFiles = "total_files", dataSize = "data_size"
        }
    }

    // MARK: Wire types

    private struct Probe: Decodable {
        let messageType: String
        let hasBackupMarker: Bool
        /// The key is present with a non-null value (its type is checked when the check summary decodes).
        let hasNumErrors: Bool
        /// A count only a restore reports (`files_restored`, `bytes_restored`, `files_skipped`, `bytes_skipped`).
        let hasRestoreMarker: Bool
        /// `total_files`: on a summary, only a restore's (a backup's says `total_files_processed`).
        let hasTotalFiles: Bool
        private enum CodingKeys: String, CodingKey {
            case messageType = "message_type", numErrors = "num_errors"
            case filesNew = "files_new", snapshotID = "snapshot_id"
            case totalFilesProcessed = "total_files_processed", dataAdded = "data_added"
            case filesRestored = "files_restored", bytesRestored = "bytes_restored"
            case filesSkipped = "files_skipped", bytesSkipped = "bytes_skipped", totalFiles = "total_files"
        }
        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            messageType = try c.decode(String.self, forKey: .messageType)
            func has(_ key: CodingKeys) -> Bool { c.contains(key) && ((try? c.decodeNil(forKey: key)) == false) }
            hasBackupMarker = has(.filesNew) || has(.snapshotID) || has(.totalFilesProcessed) || has(.dataAdded)
            hasNumErrors = has(.numErrors)
            hasRestoreMarker = has(.filesRestored) || has(.bytesRestored) || has(.filesSkipped) || has(.bytesSkipped)
            hasTotalFiles = has(.totalFiles)
        }
    }

    private struct StatusWire: Decodable {
        let value: BackupStatus
        private enum CodingKeys: String, CodingKey {
            case percentDone = "percent_done", totalFiles = "total_files", filesDone = "files_done"
            case totalBytes = "total_bytes", bytesDone = "bytes_done", secondsRemaining = "seconds_remaining"
            case errorCount = "error_count", currentFiles = "current_files", secondsElapsed = "seconds_elapsed"
        }
        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            value = BackupStatus(
                percentDone: try c.decodeIfPresent(Double.self, forKey: .percentDone) ?? 0,
                totalFiles: try c.decodeIfPresent(Int.self, forKey: .totalFiles) ?? 0,
                filesDone: try c.decodeIfPresent(Int.self, forKey: .filesDone) ?? 0,
                totalBytes: try c.decodeIfPresent(Int.self, forKey: .totalBytes) ?? 0,
                bytesDone: try c.decodeIfPresent(Int.self, forKey: .bytesDone) ?? 0,
                secondsRemaining: try c.decodeIfPresent(Int.self, forKey: .secondsRemaining),
                errorCount: try c.decodeIfPresent(Int.self, forKey: .errorCount) ?? 0,
                currentFiles: try c.decodeIfPresent([String].self, forKey: .currentFiles) ?? [],
                secondsElapsed: try c.decodeIfPresent(Int.self, forKey: .secondsElapsed)
            )
        }
    }

    private struct CheckSummaryWire: Decodable {
        let value: CheckSummary
        private enum CodingKeys: String, CodingKey {
            case numErrors = "num_errors", brokenPacks = "broken_packs"
            case suggestRepairIndex = "suggest_repair_index", suggestPrune = "suggest_prune"
        }
        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            value = CheckSummary(
                numErrors: try c.decode(Int.self, forKey: .numErrors),
                brokenPacks: try c.decodeIfPresent([String].self, forKey: .brokenPacks),
                suggestRepairIndex: try c.decodeIfPresent(Bool.self, forKey: .suggestRepairIndex) ?? false,
                suggestPrune: try c.decodeIfPresent(Bool.self, forKey: .suggestPrune) ?? false
            )
        }
    }

    /// Backup errors nest the text (`{"error":{"message":…},"during":…,"item":…}`); check errors
    /// put it at the top level (`{"message":…}`).
    private struct ErrorWire: Decodable {
        let value: ResticItemError
        private enum CodingKeys: String, CodingKey { case error, message, during, item }
        private struct Nested: Decodable { let message: String }
        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let message: String
            if let nested = try c.decodeIfPresent(Nested.self, forKey: .error) {
                message = nested.message
            } else {
                message = try c.decode(String.self, forKey: .message)
            }
            value = ResticItemError(
                message: message,
                during: try c.decodeIfPresent(String.self, forKey: .during),
                item: try c.decodeIfPresent(String.self, forKey: .item)
            )
        }
    }

    private struct ExitErrorWire: Decodable {
        let code: Int
        let message: String
    }

    // MARK: Decoder

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let string = try decoder.singleValueContainer().decode(String.self)
            guard let date = parseDate(string) else {
                throw DecodingError.dataCorrupted(.init(
                    codingPath: decoder.codingPath, debugDescription: "Invalid ISO 8601 date: \(string)"))
            }
            return date
        }
        return decoder
    }()

    /// restic prints local time with an offset and microseconds (`2026-11-10T18:33:42.939137+10:30`).
    /// Accepts any fractional length, and `Z`.
    private static func parseDate(_ string: String) -> Date? {
        let styles = [
            Date.ISO8601FormatStyle(timeZoneSeparator: .colon, includingFractionalSeconds: true),
            Date.ISO8601FormatStyle(timeZoneSeparator: .colon),
        ]
        for style in styles {
            if let date = try? Date(string, strategy: style) { return date }
        }
        return nil
    }
}
