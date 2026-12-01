import Foundation

/// How much a backup holds, from restic's summary (`total_files_processed`, `total_bytes_processed`): what the next
/// backup is measured against (`PlanRunHistory.completeBackup`).
public struct BackupSize: Codable, Sendable, Equatable {
    public var files: Int
    public var bytes: Int
    /// What that backup couldn't read (the paths its record kept, `RunRecord.unreadableItems`): empty for a backup that
    /// read everything, and in state written before it existed. A later backup is only ever flagged for something
    /// that wasn't already unreadable then (`BackupShrink.of`).
    public var unreadable: [String]

    public init(files: Int, bytes: Int, unreadable: [String] = []) {
        self.files = files
        self.bytes = bytes
        self.unreadable = unreadable
    }

    public init(_ summary: BackupSummary, unreadable: [String] = []) {
        self.init(files: summary.totalFilesProcessed, bytes: summary.totalBytesProcessed, unreadable: unreadable)
    }

    /// What `record` held, with what it couldn't read; nil when restic gave it no summary.
    public init?(_ record: RunRecord) {
        guard let summary = record.summary else { return nil }
        self.init(summary, unreadable: record.unreadableItems?.map(\.path) ?? [])
    }

    private enum CodingKeys: String, CodingKey { case files, bytes, unreadable }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        files = try c.decode(Int.self, forKey: .files)
        bytes = try c.decode(Int.self, forKey: .bytes)
        unreadable = try c.decodeIfPresent([String].self, forKey: .unreadable) ?? []
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(files, forKey: .files)
        try c.encode(bytes, forKey: .bytes)
        if !unreadable.isEmpty { try c.encode(unreadable, forKey: .unreadable) }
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
/// It stays measured against the last *complete* backup, so it is flagged on every run, not only the first, until
/// what became unreadable can be read again (or is left out of the plan).
///
/// Two things are never flagged, and become the new measure:
/// - a backup that read everything (exit 0), however small: files a person deleted are theirs to delete;
/// - a warning backup that couldn't read only what the last complete backup also couldn't. Many home folders have a
///   file or two no backup can read, so their every backup is a warning; deleting a lot of data there must not look
///   like a folder gone missing. Only something *newly* unreadable can explain a backup that has shrunk.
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
    /// read everything (not a warning), restic gave no summary, there is nothing to measure against, everything it
    /// couldn't read (`unreadable`, the paths its record keeps) the baseline couldn't read either, or it holds at
    /// least half as many files and bytes as the baseline (a count or size under the minimum isn't compared).
    ///
    /// A warning with no paths to show (restic named none) counts as newly unreadable: what can't be compared isn't
    /// assumed to be the same.
    public static func of(
        outcome: RunOutcome, summary: BackupSummary?, unreadable: [String] = [], baseline: BackupSize?
    ) -> BackupShrink? {
        guard case .warning = outcome, let summary, let baseline else { return nil }
        let before = Set(baseline.unreadable)
        guard unreadable.isEmpty || unreadable.contains(where: { !before.contains($0) }) else { return nil }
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
