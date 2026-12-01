import Foundation

/// A backup whose folder listings (restic's tree packs, which it keeps in the local cache) came out unusually large:
/// the sign that a folder is changing every backup, or that a backup is storing something far bigger than the plan
/// usually does, long before the repository itself looks large.
///
/// The rule is relative to the plan's own history, so a plan that has always had big listings isn't flagged for them:
///
/// - the first backup is never flagged: it stores everything, so its listings are as large as they will ever be;
/// - a backup not over `minimumBytes` (100 MB) is never flagged, however large the multiple;
/// - a plan with fewer than `minimumBaseline` (3) earlier backups to compare with has no usual figure yet, so it is
///   flagged only above `earlyBytes` (500 MB);
/// - otherwise a backup is flagged when its listings are at least `ratio` (5) times the median of the last
///   `baselineCount` (10) unflagged backups.
///
/// A flagged backup is left out of later baselines (`baseline(_:)`), so the usual figure isn't dragged up by the very
/// growth being reported: lasting bloat keeps being flagged on every backup, while a one-off is flagged once and the
/// next ordinary backup is judged against the same usual figure as before it.
public struct ListingsGrowth: Codable, Sendable, Equatable {
    /// The thresholds the rule applies; `standard` holds the shipped values. Separate so tests can state them.
    public struct Thresholds: Sendable, Equatable {
        public var minimumBytes: Int64
        public var earlyBytes: Int64
        public var ratio: Int64

        public init(minimumBytes: Int64, earlyBytes: Int64, ratio: Int64) {
            self.minimumBytes = minimumBytes
            self.earlyBytes = earlyBytes
            self.ratio = ratio
        }

        public static let standard = Thresholds(
            minimumBytes: ListingsGrowth.minimumBytes, earlyBytes: ListingsGrowth.earlyBytes, ratio: ListingsGrowth.ratio)
    }

    public static let minimumBytes: Int64 = 100_000_000
    public static let earlyBytes: Int64 = 500_000_000
    public static let ratio: Int64 = 5
    /// How many earlier backups make up the baseline.
    public static let baselineCount = 10
    /// Fewer baseline figures than this and there is no usual figure to compare with.
    public static let minimumBaseline = 3

    /// The folder listings this backup stored.
    public var bytes: Int64
    /// The baseline's median, the figure `bytes` is measured against; nil when the baseline had fewer than
    /// `minimumBaseline` figures (the early line applied instead).
    public var usual: Int64?

    public init(bytes: Int64, usual: Int64?) {
        self.bytes = bytes
        self.usual = usual
    }

    private enum CodingKeys: String, CodingKey { case bytes, usual }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        bytes = try c.decode(Int64.self, forKey: .bytes)
        usual = try c.decodeIfPresent(Int64.self, forKey: .usual)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(bytes, forKey: .bytes)
        try c.encodeIfPresent(usual, forKey: .usual)
    }

    /// The growth of a backup that stored `bytes` of folder listings, against `baseline` (the figures from
    /// `baseline(_:)`); nil when it isn't one: the first backup, one not over `minimumBytes`, one not over `earlyBytes`
    /// when there are too few figures for a usual one, or one under `ratio` times the usual one.
    ///
    /// The usual figure is the median; of an even count, the lower of the two middle values, so a figure is only ever
    /// compared with the size of a backup that really happened.
    public static func of(
        bytes: Int64, isFirstBackup: Bool, baseline: [Int64], thresholds: Thresholds = .standard
    ) -> ListingsGrowth? {
        guard !isFirstBackup, bytes > thresholds.minimumBytes else { return nil }
        guard baseline.count >= minimumBaseline else {
            return bytes > thresholds.earlyBytes ? ListingsGrowth(bytes: bytes, usual: nil) : nil
        }
        let usual = baseline.sorted()[(baseline.count - 1) / 2]
        return bytes >= usual * thresholds.ratio ? ListingsGrowth(bytes: bytes, usual: usual) : nil
    }

    /// The figures a new backup is measured against, from `recent` (newest first): the folder listings stored by up to
    /// `baselineCount` backups that have a figure, weren't themselves flagged and weren't a plan's first backup.
    public static func baseline(_ recent: [RunRecord]) -> [Int64] {
        Array(recent.lazy.compactMap { record -> Int64? in
            guard record.operation == .backup, record.listingsGrowth == nil, !record.isFirstBackup else { return nil }
            return record.listingsStored
        }.prefix(baselineCount))
    }
}
