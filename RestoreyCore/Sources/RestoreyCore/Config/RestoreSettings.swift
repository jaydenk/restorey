import Foundation

/// Mac-wide restore settings, kept in `config.json` beside the network rules and the notifications
/// (`ConfigFile.restore`). Additive to schema 5: a config without the key decodes to `defaults`.
/// JSON: `{"keepNewBackupsReady":false}`.
public struct RestoreSettings: Codable, Sendable, Equatable {
    /// "Keep new backups ready to browse" (design of 8 Dec 2026, browsing): the agent reads each backup's contents into
    /// its index once the backup and its tidy-up have ended, so Restore Files opens it at once. Only backups made while
    /// it is on; off, a backup is read the first time it is browsed.
    public var keepNewBackupsReady: Bool

    public init(keepNewBackupsReady: Bool = false) {
        self.keepNewBackupsReady = keepNewBackupsReady
    }

    /// Off: a read costs about a minute of restic and the network per backup, so it is asked for, not assumed.
    public static let defaults = RestoreSettings()

    private enum CodingKeys: String, CodingKey { case keepNewBackupsReady }

    /// Hand-written so a missing key takes its default.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        keepNewBackupsReady = try c.decodeIfPresent(Bool.self, forKey: .keepNewBackupsReady) ?? Self.defaults.keepNewBackupsReady
    }
}
