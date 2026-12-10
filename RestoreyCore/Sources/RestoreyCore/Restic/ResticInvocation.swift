import Foundation

/// The arguments and environment for one restic process. Every restic run in Restorey is built by
/// `makeInvocation`, so this is the single place the flags are decided. Flag names are pinned to
/// the vendored restic by `ResticInvocationAcceptanceTests`.
public struct ResticInvocation: Sendable, Equatable {
    public var arguments: [String]
    public var environment: [String: String]

    public init(arguments: [String], environment: [String: String]) {
        self.arguments = arguments
        self.environment = environment
    }
}

/// Everything the builder needs that is not part of the plan.
public struct ResticContext: Sendable {
    /// Passed as `--cache-dir` exactly as given.
    public var cacheDirectory: URL
    /// The agent executable, which answers `print-password --plan <id>` for `RESTIC_PASSWORD_COMMAND`.
    public var helperExecutable: URL
    /// The AWS shared credentials file restic reads through `credential_process`. S3 plans only.
    public var credentialsFile: URL?
    /// Environment values for raw plans, read from the keychain by the caller. Ignored for S3 plans.
    public var rawEnvironment: [String: String]
    public var homeDirectory: URL
    /// The Mac-wide upload limit (`NetworkSettings.uploadLimitKiB`), KiB/s. A backup to a networked
    /// repository gets its share (`effectiveUploadLimitKiB`); every other command and repository ignores it.
    public var macWideUploadLimitKiB: Int?
    /// The backups to networked repositories uploading as this one starts, counting itself.
    public var networkedBackupsRunning: Int
    /// How long the maintenance commands (`forget`, `prune`, `check`, `stats`) wait for a lock another client
    /// holds, as restic's `--retry-lock` duration. Five minutes in the agent; tests shorten it.
    public var maintenanceRetryLock: String
    /// This run's "Back up anyway" list (`MarkedNotForBackup.keepFileData`), which restic reads as
    /// `RESTIC_BACKUP_MARKED_KEEP_FILE`. With `markedReportFile`, set when the plan skips items apps mark as not for
    /// backup; a backup is given the skip only when both are.
    public var markedKeepFile: URL?
    /// The empty, private file restic appends each skipped path to (`RESTIC_BACKUP_MARKED_REPORT_FILE`;
    /// `MarkedNotForBackup.reportedPaths` reads it back). Restic never creates it.
    public var markedReportFile: URL?
    /// Where the plan's local repository folder leads once links are followed (`SourcePaths.resolvingLinks`), worked
    /// out by the caller off its actor: a backup excludes it as well as the path as given. Nil when not resolved; the
    /// builder never reads the file system itself (final review I1).
    public var repositoryLinkTarget: String?
    /// Other file systems mounted inside the plan's folders (`OtherFileSystems.current`), found by the caller off its
    /// actor. With one file system on, `backup` leaves each out as a literal folder, so restic never reads the
    /// mount-point folder from the mounted file system; with it off, restic backs up what is inside them.
    public var otherFileSystemMountPoints: [String]
    /// The part of the repository's pack files a `check` also reads back and verifies, as restic's
    /// `--read-data-subset` takes it (`CheckSubset.argument`: "3/12"). Nil: the check reads no pack data. The runner
    /// sets it for the check a read-back is due with (`CheckSubset.due`).
    public var checkReadDataSubset: String?
    /// What the plan's last complete backup held (`PlanRunHistory.completeBackup`). With it, `backup` passes
    /// `--no-scan`: restic's scanner is a second walk of every folder whose only product is the totals behind the
    /// percentage, and those are known closely enough from last time (`BackupStatus.estimated`). Nil for a first
    /// backup, which keeps the scanner.
    public var backupEstimate: BackupSize?
    /// The Restore Files list (`PlanRunner.listSnapshots`): `snapshots` with `--no-lock`, so it reads beside a backup
    /// or any other client without waiting for, or failing on, a lock. Only `snapshots` reads it.
    public var snapshotsWithoutLock = false
    /// What a restore brings back, in full (`RestoreRequest.selection`): the operation keeps only a summary, since it
    /// is stored with every History record. Only `restore` reads it.
    public var restoreSelection: RestoreSelection?
    /// The new, empty folder a restore writes into (`--target`), made by the runner. Only `restore` reads it.
    public var restoreTarget: URL?

    public init(
        cacheDirectory: URL,
        helperExecutable: URL,
        credentialsFile: URL?,
        rawEnvironment: [String: String],
        homeDirectory: URL,
        macWideUploadLimitKiB: Int? = nil,
        networkedBackupsRunning: Int = 1,
        maintenanceRetryLock: String = "5m",
        markedKeepFile: URL? = nil,
        markedReportFile: URL? = nil,
        repositoryLinkTarget: String? = nil,
        otherFileSystemMountPoints: [String] = [],
        checkReadDataSubset: String? = nil,
        backupEstimate: BackupSize? = nil
    ) {
        self.cacheDirectory = cacheDirectory
        self.helperExecutable = helperExecutable
        self.credentialsFile = credentialsFile
        self.rawEnvironment = rawEnvironment
        self.homeDirectory = homeDirectory
        self.macWideUploadLimitKiB = macWideUploadLimitKiB
        self.networkedBackupsRunning = networkedBackupsRunning
        self.maintenanceRetryLock = maintenanceRetryLock
        self.repositoryLinkTarget = repositoryLinkTarget
        self.markedKeepFile = markedKeepFile
        self.markedReportFile = markedReportFile
        self.otherFileSystemMountPoints = otherFileSystemMountPoints
        self.checkReadDataSubset = checkReadDataSubset
        self.backupEstimate = backupEstimate
        self.restoreTarget = nil
    }
}

/// One restic operation. Persisted in run records, so the JSON is explicit:
/// `{"type":"forget","dryRun":true}`, `{"type":"snapshots","allHosts":false}`, `{"type":"backup"}`,
/// `{"type":"stats"}`, `{"type":"forgetPreview","of":"beforeAdoption"}`, `{"type":"forgetSnapshots","ids":["…"]}`. A build that doesn't
/// know a type drops that record rather than the history.
public enum ResticOperation: Codable, Sendable, Equatable {
    case initRepository
    case backup
    case forget(dryRun: Bool)
    case prune
    case check
    /// `allHosts: true` lists every host's snapshots (adopting a repository) and omits `--host`.
    case snapshots(allHosts: Bool)
    case unlock
    /// `cat config`: reads the repository's config, which exists only once a repository has been
    /// initialised. `createRepository` uses it to tell "exists" (0) from "nothing there" (10).
    case catConfig
    /// `stats --mode raw-data`: the size of the whole repository as stored (Ruling P2-9), every host's
    /// data included. Run after a successful prune and after an adopt.
    case stats
    /// `forget --dry-run --no-lock` with the plan's retention, over a timeline that puts the plan's earlier snapshots
    /// of one kind with its current ones (Task 14b), so retention treats them as the plan's own: for snapshots from
    /// before adoption, every snapshot of the host grouped by `host,paths` (no `--tag`); for previous folder lists, the
    /// plan's own tag grouped by `host,tags` (the folders left out). `EarlierSnapshots` then picks, snapshot by snapshot,
    /// the ones the action is about. Removes nothing and takes no lock, so it is never recorded.
    case forgetPreview(EarlierSnapshotKind)
    /// `forget <ids>`: removes exactly these snapshots, with no policy and no filter (Task 14b). Only ever built from
    /// IDs the user confirmed that a fresh `forgetPreview` still puts in the action's scope (`EarlierSnapshots`). Its
    /// record keeps the IDs restic removed, so the history says exactly what went.
    case forgetSnapshots(ids: [String])
    /// `restore <id> --target <new folder>`, or for one item `restore <id>:<its folder> --include /<its name>`, so the
    /// item arrives directly under the target (design of 8 Dec 2026). The target is `ResticContext.restoreTarget`:
    /// always a new, empty folder, so nothing is overwritten and nothing deleted.
    case restore(RestoreItems)
    /// `ls --no-lock <id>`: everything one snapshot holds, for its index (design of 8 Dec 2026, browsing). Reads only
    /// and takes no lock, so it runs beside a backup. Never recorded.
    case listContents(snapshotID: String)

    /// A restore from the app. Its records are in History, but aren't the plan's backup work.
    public var isRestore: Bool {
        if case .restore = self { true } else { false }
    }

    /// A short, stable, file-name-safe name for this operation, used in run log file names.
    /// Never change an existing value: it would orphan the names of logs already on disk.
    public var logSlug: String {
        switch self {
        case .initRepository: "init"
        case .backup: "backup"
        case .forget(let dryRun): dryRun ? "forget-dry-run" : "forget"
        case .prune: "prune"
        case .check: "check"
        case .snapshots(let allHosts): allHosts ? "snapshots-all-hosts" : "snapshots"
        case .unlock: "unlock"
        case .catConfig: "cat-config"
        case .stats: "stats"
        case .forgetPreview(let kind): "forget-preview-\(kind.rawValue)"
        case .forgetSnapshots: "forget-snapshots"
        case .restore: "restore"
        case .listContents: "ls"
        }
    }

    private enum CodingKeys: String, CodingKey { case type, dryRun, allHosts, ids, of, snapshotID, path }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "initRepository": self = .initRepository
        case "backup": self = .backup
        case "forget": self = .forget(dryRun: try c.decode(Bool.self, forKey: .dryRun))
        case "prune": self = .prune
        case "check": self = .check
        case "snapshots": self = .snapshots(allHosts: try c.decode(Bool.self, forKey: .allHosts))
        case "unlock": self = .unlock
        case "catConfig": self = .catConfig
        case "stats": self = .stats
        case "forgetPreview":
            let raw = try c.decode(String.self, forKey: .of)
            guard let kind = EarlierSnapshotKind(rawValue: raw) else {
                throw UnknownCase.error(kind: "earlier snapshot kind", name: raw, in: c, forKey: .of)
            }
            self = .forgetPreview(kind)
        case "forgetSnapshots": self = .forgetSnapshots(ids: try c.decode([String].self, forKey: .ids))
        // The selection's own keys sit beside `type`, and its decoding checks them again.
        case "restore": self = .restore(try RestoreItems(from: decoder))
        case "listContents": self = .listContents(snapshotID: try c.decode(String.self, forKey: .snapshotID))
        case let other: throw UnknownCase.error(kind: "restic operation", name: other, in: c, forKey: .type)
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .initRepository: try c.encode("initRepository", forKey: .type)
        case .backup: try c.encode("backup", forKey: .type)
        case .forget(let dryRun):
            try c.encode("forget", forKey: .type)
            try c.encode(dryRun, forKey: .dryRun)
        case .prune: try c.encode("prune", forKey: .type)
        case .check: try c.encode("check", forKey: .type)
        case .snapshots(let allHosts):
            try c.encode("snapshots", forKey: .type)
            try c.encode(allHosts, forKey: .allHosts)
        case .unlock: try c.encode("unlock", forKey: .type)
        case .catConfig: try c.encode("catConfig", forKey: .type)
        case .stats: try c.encode("stats", forKey: .type)
        case .forgetPreview(let kind):
            try c.encode("forgetPreview", forKey: .type)
            try c.encode(kind.rawValue, forKey: .of)
        case .forgetSnapshots(let ids):
            try c.encode("forgetSnapshots", forKey: .type)
            try c.encode(ids, forKey: .ids)
        case .listContents(let snapshotID):
            try c.encode("listContents", forKey: .type)
            try c.encode(snapshotID, forKey: .snapshotID)
        case .restore(let items):
            try c.encode("restore", forKey: .type)
            // The summary's own keys sit beside `type`.
            try items.encode(to: encoder)
        }
    }
}

/// Builds the restic invocation for `op`.
///
/// Callers must refuse a plan whose `validationErrors()` is non-empty before calling this; the
/// builder does not throw, so an invalid host label or source would reach restic as given.
///
/// Values are joined to their flag with `=` so one starting with `-` is never read as a flag.
///
/// Safety properties, each covered by a test:
/// - `forget` is always limited to this plan's host and `restorey:<id>` tag and never prunes, so it
///   cannot delete snapshots that Restorey did not make. The two exceptions are the user's own, confirmed
///   (Task 14b): `forgetPreview` is a dry run that takes no lock and removes nothing, and `forgetSnapshots`
///   removes only the IDs it is given.
/// - `unlock` never passes `--remove-all`.
/// - The repository password is never in the environment, only the command that fetches it.
/// - A raw plan's own environment values can't replace the variables Restorey sets, the list of attributes a backup
///   leaves out included.
/// - S3 plans get a profile in the credentials file and no `AWS_*` key variables.
public func makeInvocation(_ op: ResticOperation, plan: Plan, context: ResticContext) -> ResticInvocation {
    let tag = "restorey:\(plan.id.uuidString)"
    var args: [String]

    switch op {
    case .initRepository:
        args = ["init"] + common(context)
    case .backup:
        // `--verbose` once is restic's verbosity 2 (0.20.0 `internal/global/global.go`; `--verbose=2` is 3), at which
        // `backup --json` prints a `verbose_status` line per file and folder (`internal/ui/backup/json.go`), for the
        // backup's biggest additions (Task 16d). In JSON mode it prints nothing else.
        args = ["backup"] + common(context) + ["--verbose"]
            // The totals come from the last complete backup instead of a second walk of every folder.
            + (context.backupEstimate == nil ? [] : ["--no-scan"])
            + ["--host=\(plan.hostLabel)", "--tag=\(tag)",
               "--skip-if-unchanged", "--exclude-cloud-files", "--exclude-caches"]
            + packSize(plan)
        if plan.oneFileSystem {
            args.append("--one-file-system")
            // restic keeps a mount point it skips the inside of, and reads that folder from the mounted file system
            // (`OtherFileSystems`): left out whole instead.
            for path in context.otherFileSystemMountPoints { args.append("--exclude=\(DefaultExclusions.pattern(forFolder: path))") }
        }
        // The Mac-wide limit is for the network (Ruling P2-7): a folder or drive gets the plan's own alone.
        let limit = plan.repository.needsNetwork
            ? effectiveUploadLimitKiB(
                plan: plan.uploadLimitKiB, macWide: context.macWideUploadLimitKiB,
                networkedBackupsRunning: context.networkedBackupsRunning)
            : plan.uploadLimitKiB
        if let limit { args += ["--limit-upload", String(limit)] }
        for pattern in plan.exclusions { args.append("--exclude=\(pattern)") }
        // A local repository is never part of its own backup, however the plan's folders are chosen: left out by the
        // path as given and, if a link leads elsewhere, by the place it leads to (Task 1), which the caller resolved.
        if let repositoryPath = plan.repository.localFolderPath {
            let resolved = context.repositoryLinkTarget.map(SourcePaths.standardised) ?? repositoryPath
            for path in resolved == repositoryPath ? [repositoryPath] : [repositoryPath, resolved] {
                args.append("--exclude=\(DefaultExclusions.pattern(forFolder: path))")
            }
        }
        // A relative pattern matches a whole path component at any depth (restic 0.20.0
        // internal/filter/filter.go), so `*.pvm` also excludes a `.pvm` bundle directory; `--iexclude`
        // lower-cases pattern and path. Invalid entries never get here: the plan fails validation.
        // Fewer patterns for the same files (`Plan.fileTypePatterns`): restic tries each one against every component
        // of every path.
        for pattern in Plan.fileTypePatterns(plan.fileTypeExclusions) { args.append("--iexclude=\(pattern)") }
        args += ["--"] + plan.sources
    case .forget(let dryRun):
        let r = plan.retention
        args = ["forget"] + common(context) + cleanupCache
            + ["--host=\(plan.hostLabel)", "--tag=\(tag)", "--group-by", "host,paths,tags",
               "--keep-hourly", String(r.hourly), "--keep-daily", String(r.daily),
               "--keep-weekly", String(r.weekly), "--keep-monthly", String(r.monthly)]
        if dryRun { args.append("--dry-run") }
        args += ["--retry-lock", context.maintenanceRetryLock]
    case .forgetPreview(let kind):
        // `--no-lock` is allowed only with `--dry-run` (restic 0.20.0 cmd_forget.go), and then forget opens the
        // repository without its exclusive lock, so the count can be taken while another client works.
        let r = plan.retention
        let timeline: [String] = switch kind {
        case .beforeAdoption: ["--group-by", "host,paths"]
        case .previousFolderLists: ["--tag=\(tag)", "--group-by", "host,tags"]
        }
        args = ["forget"] + common(context)
            + ["--no-lock", "--dry-run", "--host=\(plan.hostLabel)"] + timeline
            + ["--keep-hourly", String(r.hourly), "--keep-daily", String(r.daily),
               "--keep-weekly", String(r.weekly), "--keep-monthly", String(r.monthly)]
    case .forgetSnapshots(let ids):
        // No policy and no filter: given IDs, restic removes those snapshots. restic 0.20.0 fails the whole command,
        // removing nothing, when one of them can't be loaded (a filter given with IDs fails it too: `FindAll`,
        // `internal/data/snapshot_find.go`); `PlanRunner.removeEarlier` looks again and retries without the gone ones.
        args = ["forget"] + common(context) + ["--retry-lock", context.maintenanceRetryLock, "--"] + ids
    case .prune:
        args = ["prune"] + common(context) + cleanupCache + packSize(plan) + ["--retry-lock", context.maintenanceRetryLock]
    case .check:
        args = ["check"] + common(context) + cleanupCache + ["--retry-lock", context.maintenanceRetryLock]
        // Joined with `=`, like every value that isn't a number of the builder's own.
        if let subset = context.checkReadDataSubset { args.append("--read-data-subset=\(subset)") }
    case .snapshots(let allHosts):
        args = ["snapshots"] + common(context) + (context.snapshotsWithoutLock ? ["--no-lock"] : [])
        if !allHosts { args.append("--host=\(plan.hostLabel)") }
    case .unlock:
        args = ["unlock"] + common(context)
    case .catConfig:
        args = ["cat", "config"] + common(context)
    case .restore(let items):
        // Values joined with `=`, and the snapshot after `--`, like every value that isn't the builder's own. The
        // ID is given in full, so no `--host`, `--tag` or `--path` chooses it. No `--delete`, `--overwrite` or
        // `--verify`: the target is new and empty, and restic checks each blob as it downloads it. Every item is an
        // `--include` on the command line, never in a pattern file (`RestoreSelection.itemLimit`).
        // The runner always sets the selection and the target. Without them the command names the summary's snapshot
        // and no target, which restic refuses, restoring nothing.
        args = ["restore"] + common(context)
        if let target = context.restoreTarget { args.append("--target=\(target.path)") }
        if let selection = context.restoreSelection, selection.snapshotID == items.snapshotID,
            let folder = selection.sharedFolder
        {
            args += selection.includePatterns.map { "--include=\($0)" } + ["--", "\(selection.snapshotID):\(folder)"]
        } else if items.count == 0, context.restoreSelection?.paths.isEmpty != false {
            args += ["--", items.snapshotID]
        }
        // Items asked for with no list of them to hand: no snapshot is named, so restic refuses the command instead
        // of restoring the whole backup.
    case .listContents(let snapshotID):
        // The whole snapshot in one call: one folder at a time costs restic's start-up, about four seconds against B2,
        // for every folder (measured 8 Dec 2026). An ID that isn't a full one names nothing, and restic refuses it.
        args = ["ls"] + common(context) + ["--no-lock"] + (SnapshotEntry.isValidID(snapshotID) ? ["--", snapshotID] : [])
    case .stats:
        // No `--host`: the size is the repository's, whichever Macs back up to it. A shared lock, so it waits
        // like the maintenance commands rather than failing at once while another client prunes.
        args = ["stats"] + common(context) + ["--mode", "raw-data", "--retry-lock", context.maintenanceRetryLock]
    }

    var environment = environment(plan: plan, context: context)
    // A raw repository's environment can set none of the skip's variables: cleared for every operation, then set below.
    for name in markedItemsVariables { environment[name] = nil }
    // Only a backup reads attributes; Restorey's build of restic leaves these out (`DefaultExclusions`).
    if case .backup = op, !DefaultExclusions.extendedAttributes.isEmpty {
        environment[excludedAttributesVariable] = DefaultExclusions.extendedAttributes.joined(separator: ",")
    }
    // Items apps mark as not for backup: Restorey's build of restic checks the attribute of each item as it walks
    // (`MarkedNotForBackup`), so no list is made beforehand.
    if case .backup = op, plan.skipsItemsMarkedNotForBackup, let keep = context.markedKeepFile,
        let report = context.markedReportFile
    {
        environment[skipMarkedVariable] = "1"
        environment[markedKeepFileVariable] = keep.path
        environment[markedReportFileVariable] = report.path
    }
    return ResticInvocation(arguments: args, environment: environment)
}

/// The variables Restorey's build of restic reads to skip items marked not for backup
/// (`patches/restic-0.20.0-restorey.2.patch`): the switch, the NUL-terminated "Back up anyway" paths, and the file it
/// appends each skipped path to.
let skipMarkedVariable = "RESTIC_BACKUP_SKIP_MARKED"
let markedKeepFileVariable = "RESTIC_BACKUP_MARKED_KEEP_FILE"
let markedReportFileVariable = "RESTIC_BACKUP_MARKED_REPORT_FILE"
private let markedItemsVariables = [skipMarkedVariable, markedKeepFileVariable, markedReportFileVariable]

/// The version of the restic Restorey bundles, as `restic version` prints it: upstream 0.20.0 with Restorey's patch
/// (`scripts/fetch-binaries.sh` pins it; `ResticInvocationAcceptanceTests` checks it against the vendored binary).
public let bundledResticVersion = "0.20.0-restorey.2"

/// The variable Restorey's build of restic reads the attribute names from: exact names, separated by commas.
let excludedAttributesVariable = "RESTIC_BACKUP_EXCLUDE_XATTR"

/// Which part of a repository's pack files a `check` also reads back (`ResticContext.checkReadDataSubset`), and when
/// (design spec §6.1: `restic check --read-data-subset=n/12`, rotating n, monthly).
///
/// A plain `check` verifies the repository's structure: snapshots, index and folder lists, and that every pack file
/// is there at its expected size. It never reads what is in the packs, so a pack damaged where it is stored (a
/// failing drive, bit rot, a bad upload) is found only when a restore needs it. `--read-data-subset=n/t` also reads
/// and verifies the packs of group `n` of `t` (restic 0.20.0 `cmd_check.go`: groups by the pack ID's first byte, `t`
/// up to 256). One group in 12 about once a month, the next group each time, reads the whole repository about once a
/// year.
///
/// It rides on the weekly check rather than being a second one: the first check four weeks or more after the last
/// read-back carries the flag. For every repository, one reached over the network included: there it is a download
/// of about a twelfth of the repository (free on Backblaze B2 up to three times what is stored; other providers may
/// charge), and the Retention tab says so (`RetentionSummary.checkNote`).
public enum CheckSubset {
    public static let groups = 12
    /// Four weeks: with weekly checks, twelve read-backs take about eleven months.
    public static let interval: TimeInterval = 28 * 86_400

    /// The group a check starting at `now` reads back, or nil when no read-back is due: none in the four weeks after
    /// the last one that passed, or after the plan was made when there has been none. The group after the last that
    /// passed, so one that failed, or never finished, is read again by the next check. A clock that went backwards
    /// makes it due, as for the other maintenance.
    public static func due(plan: Plan, history: PlanRunHistory, now: Date) -> Int? {
        let last = history.lastReadBackAt ?? plan.createdAt
        guard now < last || now.timeIntervalSince(last) >= interval else { return nil }
        let previous = history.lastReadBackGroup ?? 0
        return ((previous % groups) + groups) % groups + 1
    }

    /// restic's `--read-data-subset` value for `group`: "3/12".
    public static func argument(_ group: Int) -> String { "\(group)/\(groups)" }
}

/// restic's `--cleanup-cache` removes its old cache directories (restic's global flag, present in 0.19.1 and 0.20.0), so the cache
/// of a repository the Mac has stopped using doesn't stay for ever. Maintenance runs carry it (product spec,
/// "maintenance runs clean the cache"); a backup does not, to keep it off the hot path.
private let cleanupCache = ["--cleanup-cache"]

private func common(_ context: ResticContext) -> [String] {
    ["--json", "--cache-dir", context.cacheDirectory.path]
}

private func packSize(_ plan: Plan) -> [String] {
    plan.packSizeMiB.map { ["--pack-size", String($0)] } ?? []
}

private func environment(plan: Plan, context: ResticContext) -> [String: String] {
    var env: [String: String] = [:]
    switch plan.repository {
    case .s3:
        if let file = context.credentialsFile { env["AWS_SHARED_CREDENTIALS_FILE"] = file.path }
        env["AWS_PROFILE"] = "restorey-\(plan.id.uuidString)"
        // restic 0.20.0's minio-go (v7.4.1, `file_aws_credentials.go` `loadDefaultProfiles`) also merges
        // AWS_CONFIG_FILE, by default ~/.aws/config, and one it can't parse leaves no credentials at all. An empty file
        // instead, which always exists and can't be written: Restorey's credentials file is all restic reads.
        env["AWS_CONFIG_FILE"] = "/dev/null"
    case .raw:
        // Raw values first, so they can never replace the variables set below.
        env = context.rawEnvironment
    }
    env["RESTIC_REPOSITORY"] = plan.repository.resticRepository
    env["RESTIC_PASSWORD_COMMAND"] =
        "\(shellQuoted(context.helperExecutable.path)) print-password --plan \(plan.id.uuidString)"
    env["RESTIC_PROGRESS_FPS"] = "2"
    return env
}

/// Environment variables whose values are shown by `displayCommand`.
private let visibleEnvironment: Set<String> = [
    "RESTIC_PROGRESS_FPS", "AWS_SHARED_CREDENTIALS_FILE", "AWS_CONFIG_FILE", excludedAttributesVariable,
    skipMarkedVariable, markedKeepFileVariable, markedReportFileVariable,
]

/// A shell-pasteable rendering of an invocation for run logs (Copy as restic Command has its own renderer,
/// `ResticCommandText`). Every environment value is replaced with `<…>` except the progress rate and file paths,
/// because values may be credentials, or repository URLs containing them.
public func displayCommand(_ inv: ResticInvocation) -> String {
    let env = inv.environment.keys.sorted().map { key -> String in
        let value = visibleEnvironment.contains(key) ? displayQuoted(inv.environment[key] ?? "") : "<…>"
        return "\(key)=\(value)"
    }
    return (env + ["restic"] + inv.arguments.map(displayQuoted)).joined(separator: " ")
}

/// Always single-quoted: `sh` reads every byte between single quotes as it is, newlines included. A single quote is
/// written `'\''` and a backslash `'\\'` (the quote closed, the character escaped outside it, the quote reopened): in
/// sh, bash and zsh that is the same bytes as a backslash inside the quotes, and fish, which takes `\'` and `\\` as
/// escapes even inside single quotes, reads them the same way too. One pass over the Unicode scalars, never Swift
/// `Character`s: an apostrophe with a combining mark after it is one `Character` that isn't `"'"`, yet still a raw
/// `'` to the shell. Shared with `RestoreCommands`.
func shellQuoted(_ s: String) -> String {
    var out = String.UnicodeScalarView()
    out.append("'")
    for scalar in s.unicodeScalars {
        switch scalar {
        case "'": out.append(contentsOf: #"'\''"#.unicodeScalars)
        case "\\": out.append(contentsOf: #"'\\'"#.unicodeScalars)
        default: out.append(scalar)
        }
    }
    out.append("'")
    return String(out)
}

/// Quoted unless every Unicode scalar is in a safe ASCII set (so a letter with a combining mark is quoted), when the
/// text starts with `=`, which interactive zsh expands to a command's path (`=ls` is `/bin/ls`, in an assignment's
/// value too), and when it holds `:` immediately followed by `=`, since zsh expands `=word` after a `:` in an
/// assignment's value as well (`export R=rclone:remote:=ls` is `rclone:remote:/bin/ls`). Shared with `RestoreCommands`.
func displayQuoted(_ s: String) -> String {
    let scalars = s.unicodeScalars
    let colonEquals = zip(scalars, scalars.dropFirst()).contains { $0 == ":" && $1 == "=" }
    let bare = !scalars.isEmpty && scalars.first != "=" && !colonEquals && scalars.allSatisfy(displaySafeScalars.contains)
    return bare ? s : shellQuoted(s)
}

private let displaySafeScalars = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_@%+=:,./-".unicodeScalars)
