import Foundation

/// Which alerts are currently raised for a plan. Task 9 decides when each is raised and cleared.
/// Raw values are the JSON keys of `PlanRunHistory.activeAlerts`.
public enum AlertCondition: String, Codable, Sendable, Hashable, CaseIterable {
    case backupFailed
    case checkFailed
    /// The check-in service answered a ping with a 4xx, so it won't alert anyone if backups stop.
    /// Cleared by the plan's next 2xx.
    case checkInRejected
    case configurationError
    case fullDiskAccessMissing
    /// The plan's newest backup with a folder-listings figure stored unusually large listings (`ListingsGrowth`).
    /// Never a failure. Cleared by the next backup with a figure that isn't flagged.
    case listingsGrowth
    case noRecentSuccess
    case notificationsOff
}

/// A string-keyed dictionary needs `CodingKeyRepresentable`, otherwise `[AlertCondition: …]` would
/// encode as a flat array of alternating keys and values.
extension AlertCondition: CodingKeyRepresentable {
    public var codingKey: any CodingKey { AlertKey(stringValue: rawValue) }

    public init?<T: CodingKey>(codingKey: T) {
        self.init(rawValue: codingKey.stringValue)
    }

    private struct AlertKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }
}

/// Notification bookkeeping for one raised alert.
public struct AlertNotificationState: Codable, Sendable, Equatable {
    public var raisedAt: Date
    public var lastNotifiedAt: Date?
    public var count: Int

    public init(raisedAt: Date, lastNotifiedAt: Date?, count: Int) {
        self.raisedAt = raisedAt
        self.lastNotifiedAt = lastNotifiedAt
        self.count = count
    }
}

/// The repository's size as `restic stats --mode raw-data` last measured it (Ruling P2-9).
/// JSON: `{"bytes":…,"measuredAt":"…"}`.
public struct RepositorySize: Codable, Sendable, Equatable {
    public var bytes: Int64
    public var measuredAt: Date

    public init(bytes: Int64, measuredAt: Date) {
        self.bytes = bytes
        self.measuredAt = measuredAt
    }
}

/// What the agent remembers about one plan between launches.
public struct PlanRunHistory: Codable, Sendable, Equatable {
    public var lastSuccessAt: Date?
    public var lastAttemptAt: Date?
    /// `lastAttemptAt` as it was before the backup in progress started, kept so a Cancel can put the schedule back
    /// (`lastAttemptAfterCancel`). Set when a backup starts, cleared when its record is added. Nil in state written
    /// before it existed.
    public var attemptBeforeRun: Date?
    public var lastSnapshotAt: Date?
    public var lastForgetAt: Date?
    public var lastPruneAt: Date?
    public var lastCheckAt: Date?
    /// When a check last read back part of the stored data and passed, and which group of `CheckSubset.groups` it
    /// read: the next read-back is due four weeks later, with the next group. Nil until one has passed, and in state
    /// written before they existed.
    public var lastReadBackAt: Date?
    public var lastReadBackGroup: Int?
    /// A record that was started but not finished; recovered as `.interrupted` on launch.
    public var runningRecordID: UUID?
    /// The record `runningRecordID` names, as it should read if the agent dies before the step ends:
    /// outcome `.interrupted`, with its real operation, start time and log file. Set and cleared with
    /// `runningRecordID`. Nil in state written before it existed; recovery then rebuilds what it can.
    public var runningRecord: RunRecord?
    /// Newest first, at most `recentLimit` records. Add with `record(_:)`.
    public var recent: [RunRecord]
    public var activeAlerts: [AlertCondition: AlertNotificationState]
    public var stoppedReason: String?
    public var pausedUntil: Date?
    /// Nil until the repository has been measured, and in state written before it existed.
    public var repositorySize: RepositorySize?
    /// The newest backup that saved the data (`savedData`), kept apart from `recent` so a run of skips or
    /// failures longer than `recentLimit` can't push it out. Set by `record(_:)`. State written before it
    /// existed decodes it from `recent`.
    public var lastBackupRecord: RunRecord?
    /// Setup's confirmed removal of the snapshots from before adoption (Task 14b), waiting for the plan's next
    /// successful backup so a setup that fails never deletes anything. The runner clears it once it has run with a
    /// verdict; a lock held elsewhere or an interruption leaves it for the backup after. Nil in state written before
    /// it existed.
    public var pendingEarlierRemoval: EarlierSnapshotsConfirmation?
    /// Consecutive backups after which `pendingEarlierRemoval`'s preview failed (final review I2), with the newest reason.
    /// The failure doesn't hold back the backup's maintenance, so this is how a lasting one becomes visible
    /// (`PendingRemovalFailures.noticeThreshold`). A lock another client holds during the preview counts too: it is a preview
    /// that failed. Reset when a removal reaches a verdict or the choice is replaced. Nil in state written before it existed.
    public var pendingEarlierRemovalFailures: PendingRemovalFailures?
    /// What the newest complete backup held: one that saved the data and wasn't flagged as shrunk (`BackupShrink`),
    /// which the next warning backup is measured against. Set by `record(_:)`. State written before it existed takes
    /// it from `lastBackupRecord`.
    public var completeBackup: BackupSize?
    /// The ID of the repository the history belongs to (`RepositoryConfig`), so a plan pointed at a different
    /// repository isn't measured against the old one's backups. Nil until known, and in state written before it
    /// existed. Omitted from JSON when nil.
    public var repositoryID: String?
    /// How the plan's newest restore ended (design of 8 Dec 2026), for the Restore Files window to show until the next
    /// one starts. Nil when there has been none, and when a later build wrote one this build can't read.
    public var lastRestore: RestoreReport?
    /// The restore under way, so an agent that dies mid-restore can mark its folder incomplete and report it when it
    /// next starts (`PlanRunner.recover`). Nil when no restore is running.
    public var runningRestore: RunningRestore?

    public static let recentLimit = 50

    /// Puts `record` at the front of `recent` and drops the oldest beyond `recentLimit`. A backup that saved
    /// the data also becomes `lastBackupRecord`.
    public mutating func record(_ record: RunRecord) {
        if Self.savedData(record) {
            lastBackupRecord = record
            if record.shrink == nil, let size = BackupSize(record) { completeBackup = size }
        }
        recent.insert(record, at: 0)
        if recent.count > Self.recentLimit { recent.removeLast(recent.count - Self.recentLimit) }
    }

    /// A backup whose outcome is success, unchanged or warning (Ruling P2-4): a skip, failure, pause or
    /// maintenance step doesn't count.
    public static func savedData(_ record: RunRecord) -> Bool {
        guard record.operation == .backup else { return false }
        switch record.outcome {
        case .success, .unchanged, .warning: return true
        default: return false
        }
    }

    public init() {
        recent = []
        activeAlerts = [:]
    }

    private enum CodingKeys: String, CodingKey {
        case lastSuccessAt, lastAttemptAt, attemptBeforeRun, lastSnapshotAt, lastForgetAt, lastPruneAt, lastCheckAt
        case runningRecordID, runningRecord, recent, activeAlerts, stoppedReason, pausedUntil, repositorySize
        case lastBackupRecord, pendingEarlierRemoval, pendingEarlierRemovalFailures, completeBackup
        case lastReadBackAt, lastReadBackGroup, repositoryID, lastRestore, runningRestore
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        lastSuccessAt = try c.decodeIfPresent(Date.self, forKey: .lastSuccessAt)
        lastAttemptAt = try c.decodeIfPresent(Date.self, forKey: .lastAttemptAt)
        attemptBeforeRun = try c.decodeIfPresent(Date.self, forKey: .attemptBeforeRun)
        lastSnapshotAt = try c.decodeIfPresent(Date.self, forKey: .lastSnapshotAt)
        lastForgetAt = try c.decodeIfPresent(Date.self, forKey: .lastForgetAt)
        lastPruneAt = try c.decodeIfPresent(Date.self, forKey: .lastPruneAt)
        lastCheckAt = try c.decodeIfPresent(Date.self, forKey: .lastCheckAt)
        lastReadBackAt = try c.decodeIfPresent(Date.self, forKey: .lastReadBackAt)
        lastReadBackGroup = try c.decodeIfPresent(Int.self, forKey: .lastReadBackGroup)
        runningRecordID = try c.decodeIfPresent(UUID.self, forKey: .runningRecordID)
        // A record whose outcome, skip reason or operation is a case only a newer build knows is dropped,
        // not fatal, so a downgrade keeps the rest of the history loadable (as for alert keys below). Real
        // corruption still fails the file. A dropped in-progress record is rebuilt by recovery from its ID.
        do {
            runningRecord = try c.decodeIfPresent(RunRecord.self, forKey: .runningRecord)
        } catch where UnknownCase.isUnknownCase(error) {
            runningRecord = nil
        }
        recent = try c.decodeIfPresent([KnownRecord].self, forKey: .recent)?.compactMap(\.record) ?? []
        // Through string keys, so a condition from a newer build is dropped rather than failing the whole
        // file: a downgrade must not turn state.json into the load-error state (Ruling R48).
        let alerts = try c.decodeIfPresent([String: AlertNotificationState].self, forKey: .activeAlerts) ?? [:]
        activeAlerts = Dictionary(uniqueKeysWithValues: alerts.compactMap { key, state in
            AlertCondition(rawValue: key).map { ($0, state) }
        })
        stoppedReason = try c.decodeIfPresent(String.self, forKey: .stoppedReason)
        pausedUntil = try c.decodeIfPresent(Date.self, forKey: .pausedUntil)
        repositorySize = try c.decodeIfPresent(RepositorySize.self, forKey: .repositorySize)
        // Dropped like `runningRecord` if it names a case this build doesn't know; then, as in state written
        // before the field existed, the newest such record still in `recent` stands in.
        var lastBackup: RunRecord?
        do {
            lastBackup = try c.decodeIfPresent(RunRecord.self, forKey: .lastBackupRecord)
        } catch where UnknownCase.isUnknownCase(error) {
            lastBackup = nil
        }
        lastBackupRecord = lastBackup ?? recent.first(where: Self.savedData)
        // A scope only a newer build knows: dropped, so nothing this build can't classify is ever removed.
        do {
            pendingEarlierRemoval = try c.decodeIfPresent(EarlierSnapshotsConfirmation.self, forKey: .pendingEarlierRemoval)
        } catch where UnknownCase.isUnknownCase(error) {
            pendingEarlierRemoval = nil
        }
        pendingEarlierRemovalFailures = try c.decodeIfPresent(PendingRemovalFailures.self, forKey: .pendingEarlierRemovalFailures)
        completeBackup = try c.decodeIfPresent(BackupSize.self, forKey: .completeBackup)
            ?? lastBackupRecord.flatMap { $0.shrink == nil ? BackupSize($0) : nil }
        repositoryID = try c.decodeIfPresent(String.self, forKey: .repositoryID)
        // A report is only for showing: one that can't be read is dropped, never the history with it.
        lastRestore = (try? c.decodeIfPresent(RestoreReport.self, forKey: .lastRestore)) ?? nil
        runningRestore = (try? c.decodeIfPresent(RunningRestore.self, forKey: .runningRestore)) ?? nil
    }
}

/// A restore that restic is running: the new folder it writes into and the time of the backup it restores, which the
/// report needs and the run's record doesn't hold.
public struct RunningRestore: Codable, Sendable, Equatable {
    public var destination: String
    public var snapshotTime: Date

    public init(destination: String, snapshotTime: Date) {
        self.destination = destination
        self.snapshotTime = snapshotTime
    }
}

/// How many backups in a row couldn't finish setup's pending removal because its preview failed, and why the newest did.
public struct PendingRemovalFailures: Codable, Sendable, Equatable {
    /// From this many in a row the Overview says so.
    public static let noticeThreshold = 3

    public var count: Int
    public var reason: String

    public init(count: Int, reason: String) {
        self.count = count
        self.reason = reason
    }

    /// The reason to show, once the failure has lasted `noticeThreshold` backups.
    public var noticeReason: String? { count >= Self.noticeThreshold ? reason : nil }
}

/// A `RunRecord`, or nil when it names a case this build doesn't know (`UnknownCase`).
private struct KnownRecord: Decodable {
    var record: RunRecord?

    init(from decoder: any Decoder) throws {
        do {
            record = try RunRecord(from: decoder)
        } catch where UnknownCase.isUnknownCase(error) {
            record = nil
        }
    }
}

/// The payload of `state.json` (schema version 1), stored through `VersionedStore`.
/// JSON: `{"plans":{"<plan UUID>":{…}}}`. The plan IDs are explicit string keys: `[UUID: …]` would
/// otherwise encode as an array.
public struct RunState: Codable, Sendable, Equatable {
    public var plans: [UUID: PlanRunHistory]

    public init(plans: [UUID: PlanRunHistory] = [:]) {
        self.plans = plans
    }

    private enum CodingKeys: String, CodingKey { case plans }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let raw = try c.decodeIfPresent([String: PlanRunHistory].self, forKey: .plans) ?? [:]
        var plans: [UUID: PlanRunHistory] = [:]
        for (key, history) in raw {
            guard let id = UUID(uuidString: key) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .plans, in: c, debugDescription: "Plan key \(key) is not a UUID")
            }
            plans[id] = history
        }
        self.plans = plans
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Dictionary(uniqueKeysWithValues: plans.map { ($0.key.uuidString, $0.value) }), forKey: .plans)
    }
}
