import Foundation

/// How much a backup holds, from restic's summary (`total_files_processed`, `total_bytes_processed`): what the next
/// backup is measured against (`PlanRunHistory.completeBackup`).
public struct BackupSize: Codable, Sendable, Equatable {
    public var files: Int
    public var bytes: Int

    public init(files: Int, bytes: Int) {
        self.files = files
        self.bytes = bytes
    }

    public init(_ summary: BackupSummary) {
        self.init(files: summary.totalFilesProcessed, bytes: summary.totalBytesProcessed)
    }
}

/// A backup that couldn't read everything and came out at less than half the last complete one: the sign that a whole
/// folder was unreadable or missing, not a few files.
///
/// restic reports a folder it can't open as one error, whatever is inside it (verified with 0.19.1: a folder of 500
/// files made unreadable gives exit 3 and one archival error), so "1 file couldn't be read" can mean one file or
/// most of a home folder, and the count alone can't tell them apart. The summary can: it says how many files and
/// bytes the snapshot holds. A warning backup that holds less than half of what the last complete backup held is
/// treated as incomplete rather than as a success with a footnote:
///
/// - it doesn't count as a success for "no successful backup in N days" (`lastSuccessAt` stays);
/// - its check-in ping is `/fail`, so the dead-man's switch hears of it;
/// - retention is held back (`SkipReason.forgetHeldBackShrunk`), so the older, whole snapshots aren't thinned out in
///   favour of it;
/// - the menu, the Overview, History and the notification say so in place of the unreadable count.
///
/// It stays measured against the last *complete* backup until a backup reads everything again (exit 0), so it is
/// flagged on every run until then, not only the first. A backup that read everything is never flagged, however small:
/// files a person deleted are theirs to delete, and that backup becomes the new measure.
public struct BackupShrink: Codable, Sendable, Equatable {
    /// Below this many files (or bytes) in the last complete backup, a halving says nothing.
    public static let minimumFiles = 100
    public static let minimumBytes = 100 * 1024 * 1024

    public var files: Int
    public var previousFiles: Int
    public var bytes: Int
    public var previousBytes: Int

    public init(files: Int, previousFiles: Int, bytes: Int, previousBytes: Int) {
        self.files = files
        self.previousFiles = previousFiles
        self.bytes = bytes
        self.previousBytes = previousBytes
    }

    /// The shrink of a backup that ended `outcome` with `summary`, against `baseline`; nil when it isn't one: the backup
    /// read everything (not a warning), restic gave no summary, there is nothing to measure against, or it holds at
    /// least half as many files and bytes as the baseline (a count or size under the minimum isn't compared).
    public static func of(outcome: RunOutcome, summary: BackupSummary?, baseline: BackupSize?) -> BackupShrink? {
        guard case .warning = outcome, let summary, let baseline else { return nil }
        let now = BackupSize(summary)
        let fewerFiles = baseline.files >= minimumFiles && now.files < baseline.files - now.files
        let fewerBytes = baseline.bytes >= minimumBytes && now.bytes < baseline.bytes - now.bytes
        guard fewerFiles || fewerBytes else { return nil }
        return BackupShrink(files: now.files, previousFiles: baseline.files, bytes: now.bytes, previousBytes: baseline.bytes)
    }

    /// "Much smaller than the last complete backup: 1 file, down from 501. A folder may be missing or unreadable",
    /// the numbers grouped for `locale`: the menu's, History's and the notification's words for it, and the `/fail`
    /// ping's.
    public func sentence(locale: Locale) -> String {
        let now = files.formatted(.number.locale(locale))
        let before = previousFiles.formatted(.number.locale(locale))
        return "Much smaller than the last complete backup: \(now) \(files == 1 ? "file" : "files"), down from "
            + "\(before). A folder may be missing or unreadable"
    }
}
