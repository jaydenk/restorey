import Foundation

/// Why a run did not start. Produced by the conditions gate (Task 8), and by the runner for a backup
/// that an agent being replaced won't start (`agentUpdating`, Ruling R55).
/// JSON: `{"type":"onBattery"}`, `{"type":"batteryBelow","percent":20}`,
/// `{"type":"volumeNotMounted","volume":"Backup"}`, `{"type":"agentUpdating"}`,
/// `{"type":"skippedWiFi","name":"Home"}`, `{"type":"forgetHeldBack","unreadable":412,"previous":3}`,
/// `{"type":"forgetHeldBackShrunk","files":1,"previous":501}`.
public enum SkipReason: Codable, Sendable, Equatable {
    case onBattery
    case batteryBelow(Int)
    case constrainedNetwork
    case noNetwork
    case volumeNotMounted(String)
    /// The agent was draining before an update (or found its binary replaced), so it started no new
    /// restic step. The next agent runs the backup at once (`nextRunDate`).
    case agentUpdating
    /// The Mac is on a Wi-Fi network in the Mac-wide skip list (`NetworkSettings.skippedWiFiNames`). Carries
    /// the network's name as the Mac reports it, not the list's spelling.
    case skippedWiFi(String)
    /// A backup couldn't read many more files than the last one that saved data, so the `forget` (and the prune after
    /// it) that would have followed was not run, in case a source has gone missing or unreadable and retention would
    /// thin out the good snapshots (`PlanRunner.forgetHeldBack`). Carries this backup's unreadable count and the
    /// previous one's. Recorded on the skipped `forget`, never on a backup.
    case forgetHeldBack(unreadable: Int, previous: Int)
    /// A backup that couldn't read everything holds less than half of the last complete one (`BackupShrink`), so the
    /// `forget` (and the prune after it) that would have followed was not run. Carries this backup's file count and
    /// the last complete one's. Recorded on the skipped `forget`, never on a backup.
    case forgetHeldBackShrunk(files: Int, previous: Int)

    /// The sentence shown for a skipped run, in the menu, run logs and alerts.
    public var summary: String {
        switch self {
        case .onBattery: "Skipped while on battery"
        // No space before the sign (Australian Government Style Manual).
        case .batteryBelow(let percent): "Skipped: battery below \(percent)%"
        case .constrainedNetwork: "Skipped on a low data network"
        case .noNetwork: "Skipped: no network"
        case .volumeNotMounted(let volume): "Skipped: \(volume) isn’t connected"
        case .agentUpdating: "Skipped: Restorey was updating"
        case .skippedWiFi(let name): "Skipped on Wi-Fi “\(name)”"
        case .forgetHeldBack(let unreadable, let previous):
            "Old snapshots weren’t removed: \(unreadable) files couldn’t be read, up from \(previous) last time."
        case .forgetHeldBackShrunk(let files, let previous):
            "Old snapshots weren’t removed: the last backup is much smaller than the complete one before it "
                + "(\(files) \(files == 1 ? "file" : "files"), down from \(previous))."
        }
    }

    /// A skip for the network: none, a low data one, or a Wi-Fi network in the skip list. The scheduler runs such a
    /// plan again when the network comes back or changes.
    public var isForNetwork: Bool {
        switch self {
        case .noNetwork, .constrainedNetwork, .skippedWiFi: true
        default: false
        }
    }

    /// A skip for the battery. The scheduler runs such a plan again when mains power comes back.
    public var isForPower: Bool {
        switch self {
        case .onBattery, .batteryBelow: true
        default: false
        }
    }

    private enum CodingKeys: String, CodingKey { case type, percent, volume, name, unreadable, previous, files }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "onBattery": self = .onBattery
        case "batteryBelow": self = .batteryBelow(try c.decode(Int.self, forKey: .percent))
        case "constrainedNetwork": self = .constrainedNetwork
        case "noNetwork": self = .noNetwork
        case "volumeNotMounted": self = .volumeNotMounted(try c.decode(String.self, forKey: .volume))
        case "agentUpdating": self = .agentUpdating
        case "skippedWiFi": self = .skippedWiFi(try c.decode(String.self, forKey: .name))
        case "forgetHeldBack":
            self = .forgetHeldBack(
                unreadable: try c.decode(Int.self, forKey: .unreadable), previous: try c.decode(Int.self, forKey: .previous))
        case "forgetHeldBackShrunk":
            self = .forgetHeldBackShrunk(
                files: try c.decode(Int.self, forKey: .files), previous: try c.decode(Int.self, forKey: .previous))
        case let other: throw UnknownCase.error(kind: "skip reason", name: other, in: c, forKey: .type)
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .onBattery: try c.encode("onBattery", forKey: .type)
        case .batteryBelow(let percent):
            try c.encode("batteryBelow", forKey: .type)
            try c.encode(percent, forKey: .percent)
        case .constrainedNetwork: try c.encode("constrainedNetwork", forKey: .type)
        case .noNetwork: try c.encode("noNetwork", forKey: .type)
        case .volumeNotMounted(let volume):
            try c.encode("volumeNotMounted", forKey: .type)
            try c.encode(volume, forKey: .volume)
        case .agentUpdating: try c.encode("agentUpdating", forKey: .type)
        case .skippedWiFi(let name):
            try c.encode("skippedWiFi", forKey: .type)
            try c.encode(name, forKey: .name)
        case .forgetHeldBack(let unreadable, let previous):
            try c.encode("forgetHeldBack", forKey: .type)
            try c.encode(unreadable, forKey: .unreadable)
            try c.encode(previous, forKey: .previous)
        case .forgetHeldBackShrunk(let files, let previous):
            try c.encode("forgetHeldBackShrunk", forKey: .type)
            try c.encode(files, forKey: .files)
            try c.encode(previous, forKey: .previous)
        }
    }
}

/// How a run ended. Drives alerts and the status UI, and is persisted in run records.
/// JSON: `{"type":"success","snapshotID":"…"}` (key omitted when nil), `{"type":"warning","unreadable":3}`,
/// `{"type":"skipped","reason":{…}}`, `{"type":"failed","exitCode":2,"reason":"…"}`, and
/// `{"type":"<case>"}` for the rest.
public enum RunOutcome: Codable, Sendable, Equatable {
    case success(snapshotID: String?)
    /// Backup finished and `--skip-if-unchanged` made no snapshot.
    case unchanged
    /// Backup finished and made a snapshot, but some files could not be read (restic exit 3).
    case warning(unreadable: Int)
    case paused
    case cancelled
    case repositoryMissing
    case wrongPassword
    case credentialsUnavailable
    case locked
    /// The agent died or was killed mid-run without saying why (a crash, `kill -9`): recovery finds the
    /// run still marked in progress. Set on recovery (Task 14), never by `classify`. A failure (R21).
    case interrupted
    /// The system stopped the agent (logout, restart or shutdown: launchd's SIGTERM) and the agent
    /// stopped the run itself, restic removing its own lock (Ruling R67). Not a verdict: no alert, no
    /// check-in ping, and the backup is tried again after the short retry.
    case stoppedBySystem
    case skipped(SkipReason)
    case failed(exitCode: Int32, reason: String)

    /// The `exitCode` of a failure restic never ran for: refused before it started, or restic couldn't
    /// be started at all.
    public static let notStartedExitCode: Int32 = -1

    private enum CodingKeys: String, CodingKey { case type, snapshotID, unreadable, reason, exitCode }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "success": self = .success(snapshotID: try c.decodeIfPresent(String.self, forKey: .snapshotID))
        case "unchanged": self = .unchanged
        case "warning": self = .warning(unreadable: try c.decode(Int.self, forKey: .unreadable))
        case "paused": self = .paused
        case "cancelled": self = .cancelled
        case "repositoryMissing": self = .repositoryMissing
        case "wrongPassword": self = .wrongPassword
        case "credentialsUnavailable": self = .credentialsUnavailable
        case "locked": self = .locked
        case "interrupted": self = .interrupted
        case "stoppedBySystem": self = .stoppedBySystem
        case "skipped": self = .skipped(try c.decode(SkipReason.self, forKey: .reason))
        case "failed":
            self = .failed(
                exitCode: try c.decode(Int32.self, forKey: .exitCode),
                reason: try c.decode(String.self, forKey: .reason))
        case let other: throw UnknownCase.error(kind: "run outcome", name: other, in: c, forKey: .type)
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .success(let snapshotID):
            try c.encode("success", forKey: .type)
            try c.encodeIfPresent(snapshotID, forKey: .snapshotID)
        case .unchanged: try c.encode("unchanged", forKey: .type)
        case .warning(let unreadable):
            try c.encode("warning", forKey: .type)
            try c.encode(unreadable, forKey: .unreadable)
        case .paused: try c.encode("paused", forKey: .type)
        case .cancelled: try c.encode("cancelled", forKey: .type)
        case .repositoryMissing: try c.encode("repositoryMissing", forKey: .type)
        case .wrongPassword: try c.encode("wrongPassword", forKey: .type)
        case .credentialsUnavailable: try c.encode("credentialsUnavailable", forKey: .type)
        case .locked: try c.encode("locked", forKey: .type)
        case .interrupted: try c.encode("interrupted", forKey: .type)
        case .stoppedBySystem: try c.encode("stoppedBySystem", forKey: .type)
        case .skipped(let reason):
            try c.encode("skipped", forKey: .type)
            try c.encode(reason, forKey: .reason)
        case .failed(let exitCode, let reason):
            try c.encode("failed", forKey: .type)
            try c.encode(exitCode, forKey: .exitCode)
            try c.encode(reason, forKey: .reason)
        }
    }
}

/// What we asked restic to do when we sent it SIGINT.
public enum InterruptIntent: Sendable, Equatable {
    case pause
    case cancel
    /// The system is stopping the agent (launchd's SIGTERM at logout, restart or shutdown, Ruling R67).
    case systemStop

    /// How a run we stopped this way ends.
    public var outcome: RunOutcome {
        switch self {
        case .pause: .paused
        case .cancel: .cancelled
        case .systemStop: .stoppedBySystem
        }
    }
}

/// The error a Codable enum throws for a case name this build doesn't know, which a newer build wrote.
/// It is a `DecodingError.dataCorrupted` whose `underlyingError` is an `UnknownCase`, so a caller that
/// can do without the value (a history record) can tell it from real corruption and drop just that value.
public struct UnknownCase: Error, CustomStringConvertible {
    public var kind: String
    public var name: String
    public var description: String { "Unknown \(kind) \(name)" }

    static func error<K: CodingKey>(
        kind: String, name: String, in container: KeyedDecodingContainer<K>, forKey key: K
    ) -> DecodingError {
        let unknown = UnknownCase(kind: kind, name: name)
        return .dataCorrupted(DecodingError.Context(
            codingPath: container.codingPath + [key], debugDescription: unknown.description, underlyingError: unknown))
    }

    /// True when `error` is one of these, so the value was written by a newer build.
    public static func isUnknownCase(_ error: any Error) -> Bool {
        guard case DecodingError.dataCorrupted(let context) = error else { return false }
        return context.underlyingError is UnknownCase
    }
}

/// What started a run.
public enum RunTrigger: String, Codable, Sendable, Equatable {
    case scheduled
    case catchUp
    case manual
    case retry
}

/// One finished run, kept in `PlanRunHistory.recent`.
public struct RunRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var planID: UUID
    public var operation: ResticOperation
    public var trigger: RunTrigger
    public var startedAt: Date
    public var endedAt: Date
    public var outcome: RunOutcome
    public var summary: BackupSummary?
    /// Path of the run's log file, relative to the log directory. Empty when the run never reached
    /// restic (skipped, refused before it started) or its log could not be created.
    public var logFile: String
    /// Lines that could not be written to the run's log (`RunLogWriter.droppedLineCount`). When the log
    /// could not be created at all, every line the run tried to write counts. Omitted from JSON when 0,
    /// and 0 for records written before it existed.
    public var droppedLogLines: Int
    /// Cloud-only files the backup skipped (`--exclude-cloud-files`), counted by Restorey after a backup that saved
    /// the data; nil when not counted, or the count gave up. Information only. Omitted from JSON when nil, so
    /// records written before it existed still decode.
    public var cloudOnlySkipped: CloudOnlyCount?
    /// How many items apps mark as not for backup this backup skipped: the collapsed list passed to restic
    /// (`MarkedNotForBackup`, Task 15c). Nil when the plan's switch is off, the look gave up, or the run isn't a backup.
    public var markedNotForBackupSkipped: Int?
    /// The files a warning backup couldn't read (Task 16b): the distinct items restic reported while archiving, with a
    /// short reason, the first 100 (the warning's own count stays exact). Nil for any other run and for records written
    /// before it existed. Omitted from JSON when nil.
    public var unreadableItems: [UnreadableItem]?
    /// What a backup that made a snapshot added, biggest first (Task 16d), from restic's verbose lines. Nil for any
    /// other run, when restic printed no verbose lines, and for records written before it existed. Omitted from JSON
    /// when nil.
    public var biggestAdditions: BiggestAdditions?
    /// Set on a warning backup that holds less than half of the last complete one (`BackupShrink`): it is incomplete,
    /// not a success with a footnote. Nil for every other run and for records written before it existed. Omitted from
    /// JSON when nil.
    public var shrink: BackupShrink?
    /// The group of `CheckSubset.groups` whose stored data this check also read back and verified
    /// (`--read-data-subset`). Nil for a check of the structure alone, for every other run and for records written
    /// before it existed. Omitted from JSON when nil.
    public var readBackGroup: Int?
    /// The bytes of folder listings (restic's tree packs in the local cache) this backup stored, from
    /// `CachePacks`; nil when not measured, for every other run and for records written before it existed. Omitted
    /// from JSON when nil.
    public var listingsStored: Int64?
    /// Set on a backup whose listings came out unusually large for the plan (`ListingsGrowth`). Nil for every other
    /// run and for records written before it existed. Omitted from JSON when nil.
    public var listingsGrowth: ListingsGrowth?
    /// True for the first backup of a plan's repository, whose listings are as large as they will ever be and are never
    /// flagged or used as a baseline. Omitted from JSON when false, and false for records written before it existed.
    public var isFirstBackup: Bool

    public init(
        id: UUID, planID: UUID, operation: ResticOperation, trigger: RunTrigger,
        startedAt: Date, endedAt: Date, outcome: RunOutcome, summary: BackupSummary?, logFile: String,
        droppedLogLines: Int = 0, cloudOnlySkipped: CloudOnlyCount? = nil,
        markedNotForBackupSkipped: Int? = nil, unreadableItems: [UnreadableItem]? = nil,
        biggestAdditions: BiggestAdditions? = nil, shrink: BackupShrink? = nil, readBackGroup: Int? = nil,
        listingsStored: Int64? = nil, listingsGrowth: ListingsGrowth? = nil, isFirstBackup: Bool = false
    ) {
        self.id = id
        self.planID = planID
        self.operation = operation
        self.trigger = trigger
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.outcome = outcome
        self.summary = summary
        self.logFile = logFile
        self.droppedLogLines = droppedLogLines
        self.cloudOnlySkipped = cloudOnlySkipped
        self.markedNotForBackupSkipped = markedNotForBackupSkipped
        self.unreadableItems = unreadableItems
        self.biggestAdditions = biggestAdditions
        self.shrink = shrink
        self.readBackGroup = readBackGroup
        self.listingsStored = listingsStored
        self.listingsGrowth = listingsGrowth
        self.isFirstBackup = isFirstBackup
    }

    /// True for the record of a `forget` that wasn't run because many more files couldn't be read than last time
    /// (`SkipReason.forgetHeldBack`) or the backup came out much smaller than the last complete one
    /// (`SkipReason.forgetHeldBackShrunk`): a note on the tidy, not a skipped backup.
    public var isForgetHeldBack: Bool {
        switch outcome {
        case .skipped(.forgetHeldBack), .skipped(.forgetHeldBackShrunk): true
        default: false
        }
    }

    private enum CodingKeys: String, CodingKey {
        case id, planID, operation, trigger, startedAt, endedAt, outcome, summary, logFile, droppedLogLines, cloudOnlySkipped
        case markedNotForBackupSkipped, unreadableItems, biggestAdditions, shrink, readBackGroup
        case listingsStored, listingsGrowth, isFirstBackup
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        planID = try c.decode(UUID.self, forKey: .planID)
        operation = try c.decode(ResticOperation.self, forKey: .operation)
        trigger = try c.decode(RunTrigger.self, forKey: .trigger)
        startedAt = try c.decode(Date.self, forKey: .startedAt)
        endedAt = try c.decode(Date.self, forKey: .endedAt)
        outcome = try c.decode(RunOutcome.self, forKey: .outcome)
        summary = try c.decodeIfPresent(BackupSummary.self, forKey: .summary)
        logFile = try c.decode(String.self, forKey: .logFile)
        droppedLogLines = try c.decodeIfPresent(Int.self, forKey: .droppedLogLines) ?? 0
        cloudOnlySkipped = try c.decodeIfPresent(CloudOnlyCount.self, forKey: .cloudOnlySkipped)
        markedNotForBackupSkipped = try c.decodeIfPresent(Int.self, forKey: .markedNotForBackupSkipped)
        unreadableItems = try c.decodeIfPresent([UnreadableItem].self, forKey: .unreadableItems)
        biggestAdditions = try c.decodeIfPresent(BiggestAdditions.self, forKey: .biggestAdditions)
        shrink = try c.decodeIfPresent(BackupShrink.self, forKey: .shrink)
        readBackGroup = try c.decodeIfPresent(Int.self, forKey: .readBackGroup)
        listingsStored = try c.decodeIfPresent(Int64.self, forKey: .listingsStored)
        listingsGrowth = try c.decodeIfPresent(ListingsGrowth.self, forKey: .listingsGrowth)
        isFirstBackup = try c.decodeIfPresent(Bool.self, forKey: .isFirstBackup) ?? false
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(planID, forKey: .planID)
        try c.encode(operation, forKey: .operation)
        try c.encode(trigger, forKey: .trigger)
        try c.encode(startedAt, forKey: .startedAt)
        try c.encode(endedAt, forKey: .endedAt)
        try c.encode(outcome, forKey: .outcome)
        try c.encodeIfPresent(summary, forKey: .summary)
        try c.encode(logFile, forKey: .logFile)
        if droppedLogLines != 0 { try c.encode(droppedLogLines, forKey: .droppedLogLines) }
        try c.encodeIfPresent(cloudOnlySkipped, forKey: .cloudOnlySkipped)
        try c.encodeIfPresent(markedNotForBackupSkipped, forKey: .markedNotForBackupSkipped)
        try c.encodeIfPresent(unreadableItems, forKey: .unreadableItems)
        try c.encodeIfPresent(biggestAdditions, forKey: .biggestAdditions)
        try c.encodeIfPresent(shrink, forKey: .shrink)
        try c.encodeIfPresent(readBackGroup, forKey: .readBackGroup)
        try c.encodeIfPresent(listingsStored, forKey: .listingsStored)
        try c.encodeIfPresent(listingsGrowth, forKey: .listingsGrowth)
        if isFirstBackup { try c.encode(isFirstBackup, forKey: .isFirstBackup) }
    }
}

/// The message restic prints when the `credential_process` helper fails (Task 1 finding).
private let missingCredentialsMessage = "s3.getCredentials: no credentials found"

/// Maps a finished restic process to an outcome. Exit codes are restic's documented ones:
/// 0 success, 3 backup finished with unreadable files (for `forget`: a snapshot couldn't be removed), 10 repository missing, 11 lock failure,
/// 12 wrong password, 130 interrupted (SIGINT). `exitErrorMessage` is the `exit_error` text.
///
/// A process we interrupted is classified by what we asked for (`InterruptIntent.outcome`) when it exits 130, or when it ignored
/// SIGINT and was then killed by the SIGKILL that `ResticProcess` itself sent (`killedByUs`). Any
/// other death by signal (SIGSEGV, SIGABRT, a SIGKILL from elsewhere) is a failure, interrupted or not.
///
/// Exit 0 depends on the operation: a backup must have reported a summary (with a snapshot ID it is a
/// success, without one it is unchanged, and with no summary at all it failed, because a backup that
/// exits 0 without saying what it did cannot be trusted). Every other operation is a plain success.
public func classify(
    operation: ResticOperation,
    exitCode: Int32,
    interruptedByUs: InterruptIntent?,
    terminatedBySignal: Int32? = nil,
    killedByUs: Bool = false,
    summary: BackupSummary?,
    errors: [ResticItemError],
    droppedArchivalErrors: Int = 0,
    exitErrorMessage: String?
) -> RunOutcome {
    if let interruptedByUs, killedByUs, terminatedBySignal == SIGKILL {
        return interruptedByUs.outcome
    }
    switch exitCode {
    case 0:
        guard case .backup = operation else { return .success(snapshotID: nil) }
        guard let summary else {
            return .failed(exitCode: 0, reason: "restic finished without reporting a backup summary")
        }
        if let snapshotID = summary.snapshotID { return .success(snapshotID: snapshotID) }
        return .unchanged
    case 3:
        // Exit 3 means "some source data couldn't be read" only for a backup. For `forget` it means a
        // snapshot couldn't be removed (restic 0.20.0's documented exit codes), which is a failure of that
        // step, not unreadable files (final review M9). Any other operation has no documented 3.
        switch operation {
        case .backup: return .warning(unreadable: unreadableFileCount(errors, droppedArchival: droppedArchivalErrors))
        case .forget, .forgetSnapshots:
            return .failed(exitCode: 3, reason: exitErrorMessage.map(errorSentence) ?? errors.first?.message
                ?? "restic couldn’t remove every snapshot it was asked to forget")
        default: break
        }
    case 10: return .repositoryMissing
    case 11: return .locked
    case 12: return .wrongPassword
    case 130:
        // restic exits 130 for SIGINT and SIGTERM alike (0.20.0 cmd/restic/cleanup.go cancels its
        // context on either; main.go maps context.Canceled to 130), so a restic the system signalled
        // directly while we were stopping it for the system reads the same.
        if let interruptedByUs { return interruptedByUs.outcome }
    case 1:
        if exitErrorMessage?.contains(missingCredentialsMessage) == true { return .credentialsUnavailable }
        if let short = unreadableSnapshot(in: exitErrorMessage) {
            return .failed(exitCode: 1, reason: unreadableSnapshotSentence(short, operation: operation))
        }
        if case .check = operation, let damaged = damagedSnapshots(in: errors) {
            return .failed(exitCode: 1, reason: damagedSnapshotsSentence(damaged))
        }
    default:
        break
    }
    let reason = exitErrorMessage.map(errorSentence) ?? errors.first?.message ?? "restic exited with status \(exitCode)."
    return .failed(exitCode: exitCode, reason: reason)
}

/// The short ID of the snapshot restic couldn't load, when that is why it stopped: restic 0.20.0's own words
/// (`internal/data/snapshot.go` `LoadSnapshot`, "failed to load snapshot <short ID>: <cause>"), whatever the backend.
/// `snapshots`, `forget` and `stats` stop at any snapshot file that can't be loaded, from any client sharing the
/// repository (0.19.1 skipped it).
public func unreadableSnapshot(in exitErrorMessage: String?) -> String? {
    let prefix = "failed to load snapshot "
    guard let message = exitErrorMessage, message.hasPrefix(prefix) else { return nil }
    let id = message.dropFirst(prefix.count).prefix { $0 != ":" }
    guard !id.isEmpty, id.allSatisfy(\.isHexDigit) else { return nil }
    return String(id)
}

/// Said plainly, as the owner chose (25 Nov 2026): what can't be read and what that stops. Only the tidy-up is followed
/// by a check at once (`PlanRunner.runMaintenance`); anything else leaves it to the weekly one.
private func unreadableSnapshotSentence(_ short: String, operation: ResticOperation) -> String {
    let base = "Snapshot \(short) in this repository can’t be read"
    if case .forget(dryRun: false) = operation {
        return base + ", so old backups aren’t being tidied away. Restorey checks the repository next to find out more"
    }
    return base + ". The weekly repository check names any damaged snapshot"
}

/// The full IDs of the snapshots a check found damaged: restic 0.20.0 prints `snapshot error <ID>: <cause>` for each
/// (`cmd/restic/cmd_check.go`, `checker.SnapshotError`). Nil when there are none.
func damagedSnapshots(in errors: [ResticItemError]) -> [String]? {
    let prefix = "snapshot error "
    let ids = errors.compactMap { error -> String? in
        guard error.message.hasPrefix(prefix) else { return nil }
        let id = error.message.dropFirst(prefix.count).prefix { $0 != ":" }
        return id.count == 64 && id.allSatisfy(\.isHexDigit) ? String(id) : nil
    }
    return ids.isEmpty ? nil : ids
}

/// Names the damaged snapshots and restic's own repair (`restic repair snapshots --forget <IDs>`, which removes only
/// those snapshot files), which Restorey never runs by itself: removing snapshots is the user's call.
private func damagedSnapshotsSentence(_ ids: [String]) -> String {
    let shorts = ids.map { String($0.prefix(8)) }
    let names = shorts.count == 1 ? shorts[0] : shorts.dropLast().joined(separator: ", ") + " and " + shorts.last!
    let one = ids.count == 1
    return (one ? "Snapshot \(names) in this repository is damaged" : "Snapshots \(names) in this repository are damaged")
        + ", and old backups aren’t tidied away until \(one ? "it’s" : "they’re") removed. "
        + "restic removes \(one ? "it" : "them") with “restic repair snapshots --forget \(ids.joined(separator: " "))”, "
        + "which deletes only \(one ? "that snapshot" : "those snapshots"); Restorey doesn’t run it for you"
}

/// restic's `exit_error` text as a failure's one-line reason: its first line. restic adds lines of its own after
/// the error (the repository's location, "Is there a repository at the following location?"), which would
/// otherwise run on into every sentence the reason is put in. The whole text stays in the run's log.
func errorSentence(_ exitErrorMessage: String) -> String {
    let lines = exitErrorMessage.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
    return lines.first { !$0.isEmpty } ?? exitErrorMessage
}

/// How many files a backup left out of its snapshot: the distinct `item`s of the errors restic raised
/// while archiving (`"during":"archival"`). Final review I1. restic 0.20.0's scanner (`"during":"scan"`) only
/// estimates totals for progress, so its errors (files deleted before the archiver reached them, say) never
/// change the snapshot or the exit code (`internal/ui/backup/json.go`: `ScannerError` vs `Error`; only the
/// archiver's error callback makes the backup exit 3). A directory both phases failed on is counted once.
/// An exit 3 with no archival error still reports 1, so a restic wording change can't produce
/// "0 files couldn't be read".
///
/// `droppedArchival` is how many archival errors `ResticProcess` didn't keep past its limit. They can't be
/// de-duplicated (their items were never stored), so each counts once.
func unreadableFileCount(_ errors: [ResticItemError], droppedArchival: Int = 0) -> Int {
    let archival = errors.filter { $0.during == "archival" }
    // An archival error with no item (not seen in 0.19.1) can't be de-duplicated, so each counts once.
    let items = Set(archival.compactMap(\.item))
    let itemless = archival.filter { $0.item == nil }.count
    return max(1, items.count + itemless + droppedArchival)
}
