import Foundation
import Testing
@testable import RestoreyCore

struct ResticInvocationTests {
    private static let s3 = S3Location(
        provider: .b2,
        endpoint: URL(string: "https://s3.us-west-004.backblazeb2.com")!,
        bucket: "bucket",
        prefix: "mac"
    )
    private static let context = ResticContext(
        cacheDirectory: URL(fileURLWithPath: "/Users/x/Library/Caches/Restorey/restic"),
        helperExecutable: URL(fileURLWithPath: "/Applications/Restorey.app/Contents/MacOS/restorey-agent"),
        credentialsFile: URL(fileURLWithPath: "/Users/x/Library/Application Support/Restorey/credentials"),
        rawEnvironment: [:],
        homeDirectory: URL(fileURLWithPath: "/Users/x")
    )
    private static let cache = "/Users/x/Library/Caches/Restorey/restic"

    private func plan(
        _ repository: Repository? = nil,
        origin: RepositoryOrigin = .created,
        exclusions: [String] = ["/Users/x/Library/Caches", "**/node_modules"]
    ) -> Plan {
        var p = Plan.newHotPlan(
            name: "Home", repository: repository ?? .s3(Self.s3), origin: origin, hostLabel: "pepper",
            sources: ["/Users/x/Documents", "/Users/x/-drafts", "/Users/x/Café Notes"],
            exclusions: exclusions, now: Date(timeIntervalSince1970: 1_800_000_000)
        )
        p.id = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
        return p
    }

    private var tag: String { "restorey:11111111-2222-3333-4444-555555555555" }

    private func inv(_ op: ResticOperation, _ plan: Plan? = nil, _ context: ResticContext? = nil) -> ResticInvocation {
        makeInvocation(op, plan: plan ?? self.plan(), context: context ?? Self.context)
    }

    @Test func backupArguments() {
        let p = plan()
        #expect(inv(.backup, p).arguments == [
            "backup", "--json", "--cache-dir", Self.cache, "--verbose", "--host=pepper", "--tag=\(tag)",
            "--skip-if-unchanged", "--exclude-cloud-files", "--exclude-caches", "--pack-size", "64",
            "--one-file-system", "--exclude=/Users/x/Library/Caches", "--exclude=**/node_modules",
        ] + Plan.fileTypePatterns(DefaultExclusions.fileTypes).map { "--iexclude=\($0)" } + [
            "--", "/Users/x/Documents", "/Users/x/-drafts", "/Users/x/Café Notes",
        ])
    }

    /// Task 16d: backups run at restic's verbosity 2 (`--verbose` once; `--verbose=2` is 3, restic 0.19.1
    /// `internal/global/global.go`), the level at which `backup --json` prints a `verbose_status` line per item
    /// (`internal/ui/backup/json.go`). Nothing else is made verbose.
    @Test func onlyBackupsAreVerbose() {
        let p = plan()
        #expect(inv(.backup, p).arguments.filter { $0.hasPrefix("-v") || $0.hasPrefix("--verbose") } == ["--verbose"])
        let others: [ResticOperation] = [
            .initRepository, .forget(dryRun: false), .forget(dryRun: true), .prune, .check, .snapshots(allHosts: true),
            .snapshots(allHosts: false), .unlock, .catConfig, .stats, .forgetPreview(.beforeAdoption),
            .forgetPreview(.previousFolderLists), .forgetSnapshots(ids: ["a"]),
        ]
        for op in others {
            #expect(!inv(op, p).arguments.contains { $0.hasPrefix("-v") || $0.hasPrefix("--verbose") }, "\(op)")
        }
    }

    /// restic skips items marked not for backup itself, as it walks (`patches/restic-0.20.0-restorey.2.patch`): a backup
    /// of a plan that skips them carries the three variables, no other operation does, and a raw repository's own
    /// environment can't set them.
    @Test func aBackupSkippingMarkedItemsSetsTheThreeVariables() {
        let keep = URL(fileURLWithPath: "/Users/x/Library/Application Support/Restorey/marked/keep-a.bin")
        let report = URL(fileURLWithPath: "/Users/x/Library/Application Support/Restorey/marked/report-a.bin")
        let names = ["RESTIC_BACKUP_SKIP_MARKED", "RESTIC_BACKUP_MARKED_KEEP_FILE", "RESTIC_BACKUP_MARKED_REPORT_FILE"]
        var ctx = Self.context
        ctx.markedKeepFile = keep
        ctx.markedReportFile = report
        var p = plan()
        p.skipsItemsMarkedNotForBackup = true

        let env = inv(.backup, p, ctx).environment
        #expect(env["RESTIC_BACKUP_SKIP_MARKED"] == "1")
        #expect(env["RESTIC_BACKUP_MARKED_KEEP_FILE"] == keep.path)
        #expect(env["RESTIC_BACKUP_MARKED_REPORT_FILE"] == report.path)
        // The list no longer rides on an exclude file.
        #expect(!inv(.backup, p, ctx).arguments.contains { $0.hasPrefix("--exclude-file") })
        // Only the backup walks the sources.
        for op in [ResticOperation.forget(dryRun: false), .prune, .check, .snapshots(allHosts: false), .stats, .unlock] {
            let other = inv(op, p, ctx).environment
            for name in names { #expect(other[name] == nil, "\(op) \(name)") }
        }
        // Off, or without either file: nothing.
        var off = p
        off.skipsItemsMarkedNotForBackup = false
        var noKeep = ctx, noReport = ctx
        noKeep.markedKeepFile = nil
        noReport.markedReportFile = nil
        for (label, environment) in [
            ("skip off", inv(.backup, off, ctx).environment), ("no keep file", inv(.backup, p, noKeep).environment),
            ("no report file", inv(.backup, p, noReport).environment),
        ] {
            for name in names { #expect(environment[name] == nil, "\(label) \(name)") }
        }
        #expect(!inv(.backup, p, ctx).arguments.contains { $0.hasPrefix("--exclude-file") })

        // A raw repository's environment can set none of them: replaced when the skip is on, dropped when it is off.
        var raw = p
        raw.repository = .raw(repository: "sftp:nas:/restic", environmentNames: names)
        var rawContext = ctx
        rawContext.rawEnvironment = [
            "RESTIC_BACKUP_SKIP_MARKED": "0", "RESTIC_BACKUP_MARKED_KEEP_FILE": "/evil", "RESTIC_BACKUP_MARKED_REPORT_FILE": "/evil",
        ]
        let rawOn = inv(.backup, raw, rawContext).environment
        #expect(rawOn["RESTIC_BACKUP_SKIP_MARKED"] == "1")
        #expect(rawOn["RESTIC_BACKUP_MARKED_KEEP_FILE"] == keep.path)
        #expect(rawOn["RESTIC_BACKUP_MARKED_REPORT_FILE"] == report.path)
        raw.skipsItemsMarkedNotForBackup = false
        for name in names { #expect(inv(.backup, raw, rawContext).environment[name] == nil, Comment(rawValue: name)) }
        // The paths are not secrets: "Copy as restic command" shows them.
        #expect(displayCommand(inv(.backup, p, ctx)).contains("RESTIC_BACKUP_MARKED_KEEP_FILE='\(keep.path)'"))
    }

    @Test func adoptedBackupOmitsPackSize() {
        let args = inv(.backup, plan(origin: .adopted)).arguments
        #expect(!args.contains("--pack-size"))
    }

    @Test func uploadLimitAddsLimitUpload() {
        var p = plan()
        p.uploadLimitKiB = 500
        let args = inv(.backup, p).arguments
        let i = args.firstIndex(of: "--limit-upload")
        #expect(i != nil)
        #expect(i.map { args[$0 + 1] } == "500")
        // Options must come before the "--" that ends them.
        #expect(i! < args.firstIndex(of: "--")!)
        #expect(!inv(.backup, plan()).arguments.contains("--limit-upload"))
    }

    private func limitUpload(_ args: [String]) -> String? {
        args.firstIndex(of: "--limit-upload").map { args[$0 + 1] }
    }

    private func sharing(_ macWide: Int?, running: Int) -> ResticContext {
        var context = Self.context
        context.macWideUploadLimitKiB = macWide
        context.networkedBackupsRunning = running
        return context
    }

    /// Ruling P2-7: a backup to a networked repository gets the smaller of the plan's limit and its share
    /// of the Mac-wide one.
    @Test func backupPassesEffectiveLimit() {
        var p = plan()
        #expect(limitUpload(inv(.backup, p, sharing(1000, running: 2)).arguments) == "500")
        p.uploadLimitKiB = 300
        #expect(limitUpload(inv(.backup, p, sharing(1000, running: 2)).arguments) == "300")
        #expect(limitUpload(inv(.backup, p, sharing(nil, running: 1)).arguments) == "300")
        let raw = plan(.raw(repository: "sftp:me@nas:/srv/restic", environmentNames: []))
        #expect(limitUpload(inv(.backup, raw, sharing(1000, running: 3)).arguments) == "333")
    }

    /// The Mac-wide limit is for the network: a folder or drive repository gets only the plan's own.
    @Test func aLocalRepositoryGetsOnlyThePlansOwnLimit() {
        for location in ["/Volumes/Backup/restic", "local:/Volumes/Backup/restic"] {
            var p = plan(.raw(repository: location, environmentNames: []))
            #expect(limitUpload(inv(.backup, p, sharing(1000, running: 1)).arguments) == nil)
            p.uploadLimitKiB = 2000
            #expect(limitUpload(inv(.backup, p, sharing(1000, running: 2)).arguments) == "2000")
        }
    }

    /// Only `backup` uploads: no other command takes the limit.
    @Test func onlyBackupGetsTheMacWideLimit() {
        for op in [ResticOperation.prune, .check, .forget(dryRun: false), .initRepository] {
            #expect(limitUpload(inv(op, plan(), sharing(1000, running: 1)).arguments) == nil)
        }
    }

    @Test func theContextDefaultsToNoMacWideLimitAndOneBackup() {
        #expect(Self.context.macWideUploadLimitKiB == nil)
        #expect(Self.context.networkedBackupsRunning == 1)
    }

    @Test func sourcesAfterSeparatorEvenWhenTheyLookLikeFlags() {
        let args = inv(.backup).arguments
        let sep = args.firstIndex(of: "--")!
        #expect(args[(sep + 1)...].contains("/Users/x/-drafts"))
        #expect(!args[..<sep].contains("/Users/x/-drafts"))
    }

    @Test func leadingDashValuesCannotBeReadAsFlags() {
        var p = plan(exclusions: ["-foo"])
        p.fileTypeExclusions = []
        p.hostLabel = "-host"
        p.sources = ["-drafts"] // not a valid plan; builder-only check
        #expect(inv(.backup, p).arguments == [
            "backup", "--json", "--cache-dir", Self.cache, "--verbose", "--host=-host", "--tag=\(tag)",
            "--skip-if-unchanged", "--exclude-cloud-files", "--exclude-caches", "--pack-size", "64",
            "--one-file-system", "--exclude=-foo", "--", "-drafts",
        ])
        #expect(inv(.snapshots(allHosts: false), p).arguments.contains("--host=-host"))
        #expect(inv(.forget(dryRun: false), p).arguments.contains("--host=-host"))
    }

    @Test func aLocalRepositoryIsAlwaysExcludedFromItsOwnBackup() {
        let repo = Repository.raw(repository: "/Volumes/Disk/repo", environmentNames: [])
        let args = inv(.backup, plan(repo)).arguments
        #expect(args.contains("--exclude=/Volumes/Disk/repo"))
        // After the plan's own exclusions, before the sources.
        #expect(args.firstIndex(of: "--exclude=**/node_modules")! < args.firstIndex(of: "--exclude=/Volumes/Disk/repo")!)
        #expect(args.firstIndex(of: "--exclude=/Volumes/Disk/repo")! < args.firstIndex(of: "--")!)

        let globby = Repository.raw(repository: "local:/Volumes/Disk/re[po]", environmentNames: [])
        #expect(inv(.backup, plan(globby)).arguments.contains(#"--exclude=/Volumes/Disk/re\[po\]"#))
    }

    /// The builder never reads the disk (final review I1): where a link to the repository leads is resolved by the
    /// runner off its actor and passed in the context, and both spellings are excluded.
    @Test func aRepositoryReachedThroughASymlinkIsExcludedByBothSpellings() {
        var context = Self.context
        context.repositoryLinkTarget = "/Volumes/Real/repo"
        let args = inv(.backup, plan(.raw(repository: "/Users/me/link", environmentNames: [])), context).arguments
        #expect(args.contains("--exclude=/Users/me/link"))
        #expect(args.contains("--exclude=/Volumes/Real/repo"))

        context.repositoryLinkTarget = "/Users/me/link"
        let same = inv(.backup, plan(.raw(repository: "/Users/me/link", environmentNames: [])), context).arguments
        #expect(same.filter { $0 == "--exclude=/Users/me/link" }.count == 1, "the same place is excluded once")
    }

    /// With no resolved target, only the path as given is excluded, even when that path is a link on disk: the
    /// builder doesn't follow it.
    @Test func withoutAResolvedTargetTheBuilderDoesntFollowTheLink() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("ResticInvocationTests-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let real = root.appendingPathComponent("real")
        try fm.createDirectory(at: real, withIntermediateDirectories: true)
        let link = root.appendingPathComponent("link")
        try fm.createSymbolicLink(at: link, withDestinationURL: real)
        let args = inv(.backup, plan(.raw(repository: link.path, environmentNames: []))).arguments
        #expect(args.contains("--exclude=\(DefaultExclusions.pattern(forFolder: link.path))"))
        #expect(!args.contains("--exclude=\(DefaultExclusions.pattern(forFolder: real.resolvingSymlinksInPath().path))"))
    }

    @Test func aNetworkRepositoryAddsNoExclusion() {
        for repository in [Repository.s3(Self.s3), .raw(repository: "sftp:host:/x", environmentNames: [])] {
            let args = inv(.backup, plan(repository)).arguments
            #expect(args.filter { $0.hasPrefix("--exclude=") }.count == 2, "\(repository)")
        }
    }

    @Test func validationErrors() {
        #expect(plan().validationErrors() == [])
        var p = plan()
        p.hostLabel = " \t"
        #expect(p.validationErrors() == [.emptyHostLabel])
        p = plan(); p.hostLabel = ""
        #expect(p.validationErrors() == [.emptyHostLabel])
        p = plan(); p.sources = []
        #expect(p.validationErrors() == [.noSources])
        p = plan(); p.sources = ["/ok", "rel/path", "-drafts"]
        #expect(p.validationErrors() == [.relativeSource("rel/path"), .relativeSource("-drafts")])
    }

    @Test func forgetIsScopedToRestoreyTagAndHost() {
        let args = inv(.forget(dryRun: false)).arguments
        #expect(args == [
            "forget", "--json", "--cache-dir", Self.cache, "--cleanup-cache", "--host=pepper", "--tag=\(tag)",
            "--group-by", "host,paths,tags",
            "--keep-hourly", "24", "--keep-daily", "30", "--keep-weekly", "52", "--keep-monthly", "120",
            "--retry-lock", "5m",
        ])
        #expect(!args.contains("--prune"))
        #expect(!args.contains("--dry-run"))
    }

    @Test func forgetUsesPlanRetention() {
        var p = plan()
        p.retention = Retention(hourly: 1, daily: 2, weekly: 3, monthly: 4)
        let args = inv(.forget(dryRun: false), p).arguments
        #expect(args.contains("1") && args.contains("2") && args.contains("3") && args.contains("4"))
        let i = args.firstIndex(of: "--keep-monthly")!
        #expect(args[i + 1] == "4")
    }

    @Test func forgetDryRunAddsDryRun() {
        let args = inv(.forget(dryRun: true)).arguments
        #expect(args.contains("--dry-run"))
        #expect(args.contains("--tag=\(tag)"))
        #expect(!args.contains("--prune"))
    }

    /// Task 14b: the earlier-snapshots previews are dry runs that take no lock (restic 0.19.1 allows `--no-lock` with
    /// `forget --dry-run` only), each over a timeline that puts the earlier snapshots with the plan's current ones:
    /// before adoption, every snapshot of the host by `host,paths` (no `--tag`, so untagged ones are in it); previous
    /// folder lists, the plan's own tag by `host,tags`, folders left out.
    @Test func forgetPreviewsAreDryRunsWithoutALock() {
        var p = plan()
        p.retention = Retention(hourly: 1, daily: 2, weekly: 3, monthly: 4)
        let keep = ["--keep-hourly", "1", "--keep-daily", "2", "--keep-weekly", "3", "--keep-monthly", "4"]
        let before = inv(.forgetPreview(.beforeAdoption), p).arguments
        #expect(before == ["forget", "--json", "--cache-dir", Self.cache, "--no-lock", "--dry-run", "--host=pepper",
                           "--group-by", "host,paths"] + keep)
        #expect(!before.contains { $0.hasPrefix("--tag") })
        let previous = inv(.forgetPreview(.previousFolderLists), p).arguments
        #expect(previous == ["forget", "--json", "--cache-dir", Self.cache, "--no-lock", "--dry-run", "--host=pepper",
                             "--tag=\(tag)", "--group-by", "host,tags"] + keep)
        #expect(!(before + previous).contains("--prune"))
    }

    /// Task 14b: the confirmed removal names the snapshots and nothing else: no policy, no filter (restic ignores
    /// filters given with IDs, and says so), after `--` so an ID can never be read as a flag, and with the
    /// maintenance lock wait.
    @Test func forgetSnapshotsNamesOnlyTheConfirmedIDs() {
        let ids = [String(repeating: "a", count: 64), String(repeating: "b", count: 64)]
        let args = inv(.forgetSnapshots(ids: ids)).arguments
        #expect(args == ["forget", "--json", "--cache-dir", Self.cache, "--retry-lock", "5m", "--"] + ids)
        #expect(!args.contains { $0.hasPrefix("--keep") || $0.hasPrefix("--host") || $0.hasPrefix("--tag") })
        #expect(!args.contains("--prune") && !args.contains("--dry-run"))
    }

    /// Tests shorten the lock wait; the agent keeps restic's five minutes.
    @Test func theMaintenanceLockWaitComesFromTheContext() {
        var context = Self.context
        #expect(context.maintenanceRetryLock == "5m")
        context.maintenanceRetryLock = "2s"
        for op in [ResticOperation.forget(dryRun: false), .forgetSnapshots(ids: ["x"]), .prune, .check, .stats] {
            let args = inv(op, nil, context).arguments
            let i = args.firstIndex(of: "--retry-lock")
            #expect(i.map { args[$0 + 1] } == "2s", "\(op)")
        }
    }

    /// Maintenance runs clear out old cache directories (product spec, restic cache); a backup or restore doesn't.
    @Test func maintenanceRunsCleanUpTheCache() {
        for op in [ResticOperation.forget(dryRun: false), .forget(dryRun: true), .prune, .check] {
            #expect(inv(op).arguments.filter { $0 == "--cleanup-cache" }.count == 1, "\(op)")
        }
        for op in [ResticOperation.backup, .snapshots(allHosts: true), .stats] {
            #expect(!inv(op).arguments.contains("--cleanup-cache"), "\(op)")
        }
    }

    @Test func pruneAndCheckRetryLock() {
        #expect(inv(.prune).arguments.starts(with: ["prune", "--json", "--cache-dir", Self.cache]))
        #expect(inv(.prune).arguments.contains("--retry-lock"))
        #expect(inv(.check).arguments == ["check", "--json", "--cache-dir", Self.cache, "--cleanup-cache", "--retry-lock", "5m"])
    }

    /// A check reads back part of the pack files only when the runner asks for it (`CheckSubset.due`).
    @Test func checkReadsBackASubsetOnlyWhenAsked() {
        var context = Self.context
        #expect(!inv(.check, nil, context).arguments.contains { $0.hasPrefix("--read-data") })
        context.checkReadDataSubset = "3/12"
        #expect(inv(.check, nil, context).arguments
            == ["check", "--json", "--cache-dir", Self.cache, "--cleanup-cache", "--retry-lock", "5m", "--read-data-subset=3/12"])
        // No other command takes it.
        for op in [ResticOperation.backup, .prune, .forget(dryRun: false), .stats, .unlock] {
            #expect(!inv(op, nil, context).arguments.contains { $0.hasPrefix("--read-data") }, "\(op)")
        }
    }

    /// Spec §6.1: a read-back about once a month, four weeks after the last that passed (or after the plan was made),
    /// with the group after the last that passed, so twelve of them read every pack.
    @Test func aReadBackIsDueFourWeeksAfterTheLastWithTheNextGroup() {
        let made = Date(timeIntervalSince1970: 1_800_000_000)
        let day: TimeInterval = 86_400
        var p = plan()
        p.createdAt = made
        var history = PlanRunHistory()
        #expect(CheckSubset.due(plan: p, history: history, now: made.addingTimeInterval(27 * day)) == nil)
        #expect(CheckSubset.due(plan: p, history: history, now: made.addingTimeInterval(28 * day)) == 1)

        var groups: [Int] = []
        var now = made.addingTimeInterval(28 * day)
        for _ in 0..<13 {
            let group = CheckSubset.due(plan: p, history: history, now: now)
            groups.append(group ?? 0)
            history.lastReadBackAt = now
            history.lastReadBackGroup = group
            #expect(CheckSubset.due(plan: p, history: history, now: now.addingTimeInterval(27 * day)) == nil)
            now = now.addingTimeInterval(28 * day)
        }
        #expect(groups == Array(1...12) + [1])
        #expect(CheckSubset.argument(3) == "3/12")

        // A clock that went backwards makes it due; a stored group restic wouldn't take still gives one it does.
        history.lastReadBackAt = made.addingTimeInterval(400 * day)
        history.lastReadBackGroup = 40
        #expect(CheckSubset.due(plan: p, history: history, now: made) == 5)
        history.lastReadBackGroup = -3
        #expect((1...12).contains(CheckSubset.due(plan: p, history: history, now: made) ?? 0))
    }

    /// Ruling P2-9: the repository's size, repository-wide (no `--host`), waiting for a lock like maintenance.
    @Test func statsArguments() {
        let args = inv(.stats).arguments
        #expect(args == ["stats", "--json", "--cache-dir", Self.cache, "--mode", "raw-data", "--retry-lock", "5m"])
        #expect(!args.contains { $0.hasPrefix("--host") })
    }

    @Test func pruneUsesPackSizeWhenSet() {
        let args = inv(.prune).arguments
        let i = args.firstIndex(of: "--pack-size")
        #expect(i.map { args[$0 + 1] } == "64")
        #expect(!inv(.prune, plan(origin: .adopted)).arguments.contains("--pack-size"))
    }

    @Test func retryLockOnlyOnMaintenanceCommands() {
        for op in [
            ResticOperation.backup, .initRepository, .snapshots(allHosts: false), .snapshots(allHosts: true), .unlock,
            .catConfig, .forgetPreview(.beforeAdoption), .forgetPreview(.previousFolderLists),
        ] {
            #expect(!inv(op).arguments.contains("--retry-lock"), "\(op)")
        }
    }

    @Test func everyOperationPassesJSONAndCacheDirectory() {
        let ops: [ResticOperation] = [
            .initRepository, .backup, .forget(dryRun: false), .forget(dryRun: true), .prune, .check,
            .snapshots(allHosts: false), .snapshots(allHosts: true), .unlock, .catConfig, .stats, .forgetPreview(.beforeAdoption),
            .forgetPreview(.previousFolderLists), .forgetSnapshots(ids: ["x"]),
        ]
        for op in ops {
            let args = inv(op).arguments
            #expect(args.contains("--json"), "\(op)")
            let i = args.firstIndex(of: "--cache-dir")
            #expect(i.map { args[$0 + 1] } == Self.cache, "\(op)")
        }
    }

    @Test func snapshotsScopedToHostUnlessAllHosts() {
        #expect(inv(.snapshots(allHosts: false)).arguments == [
            "snapshots", "--json", "--cache-dir", Self.cache, "--host=pepper",
        ])
        let all = inv(.snapshots(allHosts: true)).arguments
        #expect(all == ["snapshots", "--json", "--cache-dir", Self.cache])
        #expect(!all.contains("--host"))
    }

    @Test func initIsPlain() {
        #expect(inv(.initRepository).arguments == ["init", "--json", "--cache-dir", Self.cache])
        #expect(inv(.catConfig).arguments == ["cat", "config", "--json", "--cache-dir", Self.cache])
    }

    @Test func unlockNeverRemovesAll() {
        let args = inv(.unlock).arguments
        #expect(args == ["unlock", "--json", "--cache-dir", Self.cache])
        #expect(!args.contains("--remove-all"))
    }

    @Test func s3EnvironmentHasNoAWSKeys() {
        let env = inv(.backup).environment
        let aws = env.keys.filter { $0.hasPrefix("AWS_") }.sorted()
        #expect(aws == ["AWS_CONFIG_FILE", "AWS_PROFILE", "AWS_SHARED_CREDENTIALS_FILE"])
        // restic 0.20.0's minio-go (v7.4.1) also reads AWS_CONFIG_FILE, by default ~/.aws/config: an empty file instead.
        #expect(env["AWS_CONFIG_FILE"] == "/dev/null")
        #expect(env["AWS_PROFILE"] == "restorey-11111111-2222-3333-4444-555555555555")
        #expect(env["AWS_SHARED_CREDENTIALS_FILE"] == "/Users/x/Library/Application Support/Restorey/credentials")
        #expect(env["RESTIC_REPOSITORY"] == "s3:https://s3.us-west-004.backblazeb2.com/bucket/mac")
        #expect(env["RESTIC_PROGRESS_FPS"] == "2")
    }

    @Test func passwordCommandNamesPlan() {
        let env = inv(.backup).environment
        #expect(env["RESTIC_PASSWORD_COMMAND"]
            == "'/Applications/Restorey.app/Contents/MacOS/restorey-agent' print-password --plan 11111111-2222-3333-4444-555555555555")
        // Never a literal password.
        #expect(env["RESTIC_PASSWORD"] == nil)
        #expect(env["RESTIC_PASSWORD_FILE"] == nil)
    }

    @Test func rawEnvironmentMergesButCannotOverrideCoreVariables() {
        let raw = Repository.raw(repository: "rest:http://nas/repo", environmentNames: ["RESTIC_REST_USERNAME"])
        let ctx = ResticContext(
            cacheDirectory: Self.context.cacheDirectory, helperExecutable: Self.context.helperExecutable,
            credentialsFile: nil,
            rawEnvironment: [
                "RESTIC_REST_USERNAME": "u", "RESTIC_REST_PASSWORD": "p",
                "RESTIC_REPOSITORY": "evil", "RESTIC_PASSWORD_COMMAND": "evil",
            ],
            homeDirectory: Self.context.homeDirectory
        )
        let env = inv(.backup, plan(raw), ctx).environment
        #expect(env["RESTIC_REST_USERNAME"] == "u")
        #expect(env["RESTIC_REST_PASSWORD"] == "p")
        #expect(env["RESTIC_REPOSITORY"] == "rest:http://nas/repo")
        #expect(env["RESTIC_PASSWORD_COMMAND"]?.contains("print-password") == true)
        #expect(!env.keys.contains("AWS_PROFILE"))
        #expect(!env.keys.contains("AWS_SHARED_CREDENTIALS_FILE"))
    }

    @Test func rawEnvironmentIsIgnoredForS3Plans() {
        let ctx = ResticContext(
            cacheDirectory: Self.context.cacheDirectory, helperExecutable: Self.context.helperExecutable,
            credentialsFile: Self.context.credentialsFile, rawEnvironment: ["AWS_SECRET_ACCESS_KEY": "s"],
            homeDirectory: Self.context.homeDirectory
        )
        #expect(!inv(.backup, nil, ctx).environment.keys.contains("AWS_SECRET_ACCESS_KEY"))
    }

    @Test func displayCommandHidesValues() {
        let raw = Repository.raw(repository: "rest:https://user:hunter2@nas/repo", environmentNames: ["TOKEN"])
        let ctx = ResticContext(
            cacheDirectory: Self.context.cacheDirectory, helperExecutable: Self.context.helperExecutable,
            credentialsFile: nil, rawEnvironment: ["TOKEN": "s3cr3t-token"], homeDirectory: Self.context.homeDirectory
        )
        let text = displayCommand(inv(.backup, plan(raw), ctx))
        #expect(!text.contains("hunter2"))
        #expect(!text.contains("s3cr3t-token"))
        #expect(text.contains("TOKEN=<…>"))
        #expect(text.contains("RESTIC_REPOSITORY=<…>"))
        #expect(text.contains("RESTIC_PROGRESS_FPS=2"))
        #expect(text.contains(" restic backup "))

        let s3 = displayCommand(inv(.backup))
        #expect(s3.contains("AWS_SHARED_CREDENTIALS_FILE='/Users/x/Library/Application Support/Restorey/credentials'"))
        #expect(s3.contains("AWS_PROFILE=<…>"))
        #expect(s3.contains("'/Users/x/Café Notes'"))
    }

    // MARK: Codable

    @Test func operationGoldenJSON() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        func json(_ op: ResticOperation) throws -> String {
            String(decoding: try encoder.encode(op), as: UTF8.self)
        }
        #expect(try json(.initRepository) == #"{"type":"initRepository"}"#)
        #expect(try json(.backup) == #"{"type":"backup"}"#)
        #expect(try json(.forget(dryRun: true)) == #"{"dryRun":true,"type":"forget"}"#)
        #expect(try json(.prune) == #"{"type":"prune"}"#)
        #expect(try json(.check) == #"{"type":"check"}"#)
        #expect(try json(.snapshots(allHosts: false)) == #"{"allHosts":false,"type":"snapshots"}"#)
        #expect(try json(.unlock) == #"{"type":"unlock"}"#)
        #expect(try json(.catConfig) == #"{"type":"catConfig"}"#)
        #expect(try json(.stats) == #"{"type":"stats"}"#)
        #expect(try json(.forgetPreview(.beforeAdoption)) == #"{"of":"beforeAdoption","type":"forgetPreview"}"#)
        #expect(try json(.forgetPreview(.previousFolderLists)) == #"{"of":"previousFolderLists","type":"forgetPreview"}"#)
        #expect(try json(.forgetSnapshots(ids: ["a1", "b2"])) == #"{"ids":["a1","b2"],"type":"forgetSnapshots"}"#)
    }

    @Test func operationRoundTripsAndRejectsUnknown() throws {
        let ops: [ResticOperation] = [
            .initRepository, .backup, .forget(dryRun: false), .forget(dryRun: true), .prune, .check,
            .snapshots(allHosts: false), .snapshots(allHosts: true), .unlock, .catConfig, .stats, .forgetPreview(.beforeAdoption),
            .forgetPreview(.previousFolderLists), .forgetSnapshots(ids: []), .forgetSnapshots(ids: ["a1", "b2"]),
        ]
        for op in ops {
            let data = try JSONEncoder().encode(op)
            #expect(try JSONDecoder().decode(ResticOperation.self, from: data) == op)
        }
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(ResticOperation.self, from: Data(#"{"type":"wipe"}"#.utf8))
        }
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(ResticOperation.self, from: Data(#"{"type":"forget"}"#.utf8))
        }
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(ResticOperation.self, from: Data(#"{"type":"forgetSnapshots"}"#.utf8))
        }
    }

    // MARK: Default exclusions

    /// Ruling R64a: the decided folder list, resolved against the given home and nothing else (the
    /// Time Machine plist reader is gone, so nothing is read from the real system).
    @Test func defaultExclusionsAreResolvedAgainstGivenHome() {
        let paths = DefaultExclusions.paths(home: URL(fileURLWithPath: "/Users/test"))
        let h = "/Users/test"
        #expect(paths == [
            "\(h)/Library/Caches", "\(h)/.Trash", "**/node_modules",
            "\(h)/Library/Containers/com.docker.docker/Data/vms",
            "\(h)/Library/Group Containers/HUAQ24HBR6.dev.orbstack/data",
            "\(h)/Library/Logs", "\(h)/Library/Metadata/CoreSpotlight", "\(h)/Library/Mobile Documents/.Trash",
            "\(h)/Library/Saved Application State", "\(h)/Library/Developer/Xcode/DerivedData",
            "\(h)/Library/Developer/CoreSimulator", "\(h)/Library/Suggestions", "\(h)/Library/Biome",
            "\(h)/Library/Trial", "\(h)/Library/Application Support/CloudDocs/session/db",
            "**/Mail/V*/MailData/Envelope Index*", "\(h)/.cache", "\(h)/.npm",
            "\(h)/Library/Containers/*/Data/Library/Caches", "\(h)/Library/Group Containers/*/Library/Caches",
            "\(h)/Library/Application Support/FileProvider/*/wharf",
            "\(h)/Library/Group Containers/group.com.apple.secure-control-center-preferences",
            "\(h)/Library/Group Containers/group.com.apple.CoreSpeech/Caches",
            "\(h)/Library/Application Support/BeeperTexts/worker-log.log*",
            "\(h)/Library/Application Support/BeeperTexts/logs",
            "\(h)/Library/Application Support/BeeperTexts/logs-*",
        ])
        // The owner keeps logs and project build folders: none of these become defaults.
        for unwanted in ["*.log", "**/.venv", "**/Pods", "**/target", "**/.build"] {
            #expect(!paths.contains(unwanted))
        }
    }

    @Test func everyDefaultIsUnderTheHomeOrAnyDepthPattern() {
        let paths = DefaultExclusions.paths(home: URL(fileURLWithPath: "/Users/nobody"))
        #expect(paths.allSatisfy { $0.hasPrefix("/Users/nobody/") || $0.hasPrefix("**/") })
    }

    /// restic matches with Go's `filepath.Match`, so a home path's own glob characters are escaped and
    /// match only themselves (the real-restic check is in `ResticInvocationAcceptanceTests`).
    @Test func globCharactersInTheHomePathAreEscaped() {
        #expect(DefaultExclusions.escapedGlob("/Users/a[b]*?\\c") == "/Users/a\\[b\\]\\*\\?\\\\c")
        let paths = DefaultExclusions.paths(home: URL(fileURLWithPath: "/Users/x[1]"))
        #expect(paths.first == "/Users/x\\[1\\]/Library/Caches")
        #expect(paths.contains("/Users/x\\[1\\]/Library/Containers/*/Data/Library/Caches"))
        #expect(DefaultExclusions.escapedGlob("/Users/Jo Smith") == "/Users/Jo Smith")
    }

    // MARK: File types and filesystems (Ruling R64b, R64c)

    @Test func defaultFileTypes() {
        #expect(DefaultExclusions.fileTypes == [
            "dmg", "iso", "sparseimage",
            "vmdk", "vhd", "vhdx", "vdi", "qcow2", "hdd", "hds", "pvm", "pvs", "pvi", "pva", "fdd", "vmc",
            "vmx", "vmxf", "vmsn", "vmsd", "vmem", "nvram", "mem", "vsv",
        ])
        for kept in ["log", "o", "exe", "dll", "sparsebundle"] { #expect(!DefaultExclusions.fileTypes.contains(kept)) }
        #expect(DefaultExclusions.fileTypes.allSatisfy { Plan.normalisedFileType($0) == $0 })
    }

    @Test func fileTypesBecomeCaseInsensitiveExcludesBeforeTheSources() {
        var p = plan()
        p.fileTypeExclusions = ["dmg", " VMDK "]
        let args = inv(.backup, p).arguments
        let types = args.filter { $0.hasPrefix("--iexclude=") }
        #expect(types == ["--iexclude=*.dmg", "--iexclude=*.vmdk"])
        #expect(args.firstIndex(of: "--iexclude=*.vmdk")! < args.firstIndex(of: "--")!)
        // A new plan carries the default list, folded into fewer patterns (`Plan.fileTypePatterns`).
        #expect(inv(.backup).arguments.filter { $0.hasPrefix("--iexclude=") }
            == Plan.fileTypePatterns(DefaultExclusions.fileTypes).map { "--iexclude=\($0)" })
        p.fileTypeExclusions = []
        #expect(!inv(.backup, p).arguments.contains { $0.hasPrefix("--iexclude") })
    }

    /// Extensions that differ only in their last character share one pattern with a character class: the same names
    /// match (pinned against restic by `ResticInvocationAcceptanceTests`), with fewer patterns for restic to try
    /// against every component of every path.
    @Test func fileTypesThatDifferInTheirLastCharacterShareAPattern() {
        #expect(Plan.fileTypePatterns(["pvm", "pvs", "pvi", "pva"]) == ["*.pv[aims]"])
        #expect(Plan.fileTypePatterns(["dmg", "hdd", "iso", "hds"]) == ["*.dmg", "*.hd[ds]", "*.iso"])
        // A different length is a different stem: `vhd` and `vhdx` stay apart, as do `vmx` and `vmxf`.
        #expect(Plan.fileTypePatterns(["vhd", "vhdx", "vmx", "vmxf", "vmc"]) == ["*.vhd", "*.vhdx", "*.vm[cx]", "*.vmxf"])
        // Normalised first, duplicates once, invalid entries left out.
        #expect(Plan.fileTypePatterns([" DMG", "dmg", "*.iso", "", "Dmh"]) == ["*.dm[gh]"])
        #expect(Plan.fileTypePatterns([]) == [])
        // One character, and endings a class would give another meaning, keep their own pattern.
        #expect(Plan.fileTypePatterns(["a", "b", "x-", "x^", "tar.gz", "tar.gx"]) == ["*.[ab]", "*.x-", "*.x^", "*.tar.g[xz]"])
        // A digit is as good as a letter.
        #expect(Plan.fileTypePatterns(["qcow2", "qcow3"]) == ["*.qcow[23]"])
    }

    @Test func theDefaultFileTypesFoldToEighteenPatterns() {
        #expect(Plan.fileTypePatterns(DefaultExclusions.fileTypes) == [
            "*.dmg", "*.iso", "*.sparseimage", "*.vmdk", "*.vhd", "*.vhdx", "*.vdi", "*.qcow2", "*.hd[ds]", "*.pv[aims]",
            "*.fdd", "*.vm[cx]", "*.vmxf", "*.vms[dn]", "*.vmem", "*.nvram", "*.mem", "*.vsv",
        ])
    }

    /// A backup tells Restorey's build of restic which extended attributes to leave out (`DefaultExclusions`); no other
    /// command reads attributes, and a raw plan's own environment can't replace the list.
    @Test func aBackupNamesTheAttributesToLeaveOut() {
        #expect(inv(.backup).environment["RESTIC_BACKUP_EXCLUDE_XATTR"] == "com.apple.data-container-personality")
        for op in [ResticOperation.check, .prune, .forget(dryRun: false), .stats, .unlock, .snapshots(allHosts: true)] {
            #expect(inv(op).environment["RESTIC_BACKUP_EXCLUDE_XATTR"] == nil, "\(op)")
        }
        var raw = plan()
        raw.repository = .raw(repository: "sftp:nas:/restic", environmentNames: ["RESTIC_BACKUP_EXCLUDE_XATTR"])
        var context = Self.context
        context.rawEnvironment = ["RESTIC_BACKUP_EXCLUDE_XATTR": "com.apple.quarantine"]
        #expect(inv(.backup, raw, context).environment["RESTIC_BACKUP_EXCLUDE_XATTR"] == "com.apple.data-container-personality")
        // Not a secret: "Copy as restic command" shows it.
        #expect(displayCommand(inv(.backup)).contains("RESTIC_BACKUP_EXCLUDE_XATTR=com.apple.data-container-personality"))
    }

    /// With what the last complete backup held, restic's scanner (a second walk, only for the totals) is left out.
    @Test func theScannerIsLeftOutOnlyWithAnEstimate() {
        var context = Self.context
        #expect(!inv(.backup, nil, context).arguments.contains("--no-scan"))
        context.backupEstimate = BackupSize(files: 1_300_000, bytes: 280_000_000_000)
        let args = inv(.backup, nil, context).arguments
        #expect(args.contains("--no-scan"))
        #expect(args.firstIndex(of: "--no-scan")! < args.firstIndex(of: "--")!)
        for op in [ResticOperation.check, .prune, .forget(dryRun: false), .stats] {
            #expect(!inv(op, nil, context).arguments.contains("--no-scan"), "\(op)")
        }
    }

    @Test func invalidFileTypesFailValidation() {
        for bad in ["", "  ", ".dmg", "a/b", "*.iso", "v?mdk", "[ab]", "x\\y", "two words"] {
            var p = plan()
            p.fileTypeExclusions = ["dmg", bad]
            #expect(p.validationErrors() == [.invalidFileType(bad)], "\(bad)")
        }
        var p = plan()
        p.fileTypeExclusions = ["DMG", " iso", "tar.gz"]
        #expect(p.validationErrors().isEmpty)
    }

    /// The agent checks retention itself, whatever a client sent: restic refuses a negative count and an empty
    /// policy, so either would fail every `forget` (verified against restic 0.19.1).
    @Test func retentionIsValidatedByTheAgent() {
        var p = plan()
        p.retention = Retention(hourly: 0, daily: 0, weekly: 0, monthly: 0)
        #expect(p.validationErrors() == [.retentionKeepsNothing])
        p.retention = Retention(hourly: -1, daily: 30, weekly: 52, monthly: 120)
        #expect(p.validationErrors() == [.retentionOutOfRange])
        p.retention = Retention(hourly: 0, daily: 0, weekly: 0, monthly: 10_000)
        #expect(p.validationErrors() == [.retentionOutOfRange])
        p.retention = Retention(hourly: 0, daily: 0, weekly: 0, monthly: 1)
        #expect(p.validationErrors().isEmpty)
        p.retention = Retention(hourly: 9999, daily: 9999, weekly: 9999, monthly: 9999)
        #expect(p.validationErrors().isEmpty)
    }

    @Test func oneFileSystemByDefaultAndOffWhenTurnedOff() {
        var p = plan()
        #expect(p.oneFileSystem)
        let args = inv(.backup, p).arguments
        #expect(args.contains("--one-file-system"))
        #expect(args.firstIndex(of: "--one-file-system")! < args.firstIndex(of: "--")!)
        p.oneFileSystem = false
        #expect(!inv(.backup, p).arguments.contains("--one-file-system"))
        // Only backup takes it.
        #expect(!inv(.forget(dryRun: false)).arguments.contains("--one-file-system"))
    }

    /// Other file systems mounted inside the plan's folders (fix, 23 Nov 2026): found by the runner off its actor and
    /// passed in the context, each left out as a literal folder, so restic never reads the mount-point folder from the
    /// mounted file system. With one file system off, restic backs up what is inside them, so they stay in.
    @Test func otherFileSystemsInsideTheFoldersAreExcludedWithOneFileSystemOn() {
        var context = Self.context
        context.otherFileSystemMountPoints = ["/Users/x/Library/Developer/CoreDevice/DeviceFS", "/Users/x/Or[b]"]
        var p = plan()
        let args = inv(.backup, p, context).arguments
        #expect(args.contains("--exclude=/Users/x/Library/Developer/CoreDevice/DeviceFS"))
        #expect(args.contains(#"--exclude=/Users/x/Or\[b\]"#))
        #expect(args.firstIndex(of: "--exclude=/Users/x/Library/Developer/CoreDevice/DeviceFS")! < args.firstIndex(of: "--")!)

        p.oneFileSystem = false
        #expect(!inv(.backup, p, context).arguments.contains { $0.contains("DeviceFS") })
        #expect(!inv(.forget(dryRun: false), plan(), context).arguments.contains { $0.contains("DeviceFS") })
    }

    // MARK: Restore (design of 8 Dec 2026)

    private static let snapshot = String(repeating: "ab", count: 32)

    private func restore(_ paths: [String], selectionGiven: Bool = true) throws -> [String] {
        let selection = try #require(RestoreSelection(snapshotID: Self.snapshot, paths: paths))
        var context = Self.context
        context.restoreTarget = URL(fileURLWithPath: "/Users/x/Downloads/Restored A")
        if selectionGiven { context.restoreSelection = selection }
        return inv(.restore(selection.items), nil, context).arguments
    }

    @Test func restoringEverythingNamesTheSnapshotAndTheTarget() throws {
        #expect(try restore([]) == ["restore", "--json", "--cache-dir", Self.cache, "--target=/Users/x/Downloads/Restored A", "--", Self.snapshot])
    }

    @Test func restoringOneItemNamesItsParentAndIncludesItsName() throws {
        #expect(try restore(["/Users/x/Documents/Fab*Filter"]) == [
            "restore", "--json", "--cache-dir", Self.cache, "--target=/Users/x/Downloads/Restored A",
            #"--include=/Fab\*Filter"#, "--", "\(Self.snapshot):/Users/x/Documents",
        ])
    }

    @Test func restoringSeveralItemsIncludesEachBelowTheFolderTheyShare() throws {
        #expect(try restore(["/Users/x/Documents/a", "/Users/x/Music/b c", "/Users/x/Documents/$HOME.txt"]) == [
            "restore", "--json", "--cache-dir", Self.cache, "--target=/Users/x/Downloads/Restored A",
            "--include=/Documents/a", "--include=/Music/b c", "--include=/Documents/$HOME.txt", "--", "\(Self.snapshot):/Users/x",
        ])
    }

    /// Items asked for with the list of them missing must never become a restore of the whole backup.
    @Test func itemsWithoutTheirListNameNoSnapshot() throws {
        let args = try restore(["/Users/x/Documents/a"], selectionGiven: false)
        #expect(!args.contains("--"))
        #expect(!args.contains { $0.hasPrefix(Self.snapshot) })
        // Everything needs no list.
        #expect(try restore([], selectionGiven: false).suffix(2) == ["--", Self.snapshot])
    }

    @Test func aRestoreNeverDeletesOverwritesByChoiceOrPicksByHost() throws {
        let args = try restore(["/a/b", "/a/c"])
        for flag in ["--delete", "--overwrite", "--verify", "--host", "--tag", "--path", "--exclude", "--include-file"] {
            #expect(!args.contains { $0 == flag || $0.hasPrefix(flag + "=") }, "\(flag)")
        }
    }

    /// The Restore Files list reads beside whatever else runs (owner, 8 Dec 2026): no lock, so it never waits for or
    /// fails on another client's. Only that listing: adopting a repository lists with restic's ordinary lock.
    @Test func theRestoreListTakesNoLock() {
        var context = Self.context
        context.snapshotsWithoutLock = true
        let args = inv(.snapshots(allHosts: false), nil, context).arguments
        #expect(args == ["snapshots", "--json", "--cache-dir", Self.cache, "--no-lock", "--host=pepper"])
        #expect(!inv(.snapshots(allHosts: false)).arguments.contains("--no-lock"))
        // Nothing but a listing reads the flag.
        for op in [ResticOperation.backup, .forget(dryRun: false), .prune, .check, .unlock, .stats] {
            #expect(!inv(op, nil, context).arguments.contains("--no-lock"), "\(op)")
        }
    }
}
