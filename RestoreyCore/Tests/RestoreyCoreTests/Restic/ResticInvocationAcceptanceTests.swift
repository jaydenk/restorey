import Foundation
import Synchronization
import Testing
import TestSupport
@testable import RestoreyCore

/// Runs the builder's real output against the vendored restic 0.19.1, so a renamed or invented
/// flag fails here rather than on a user's machine.
@Suite(.runsRestic) struct ResticInvocationAcceptanceTests {
    private struct Result { let status: Int32; let stdout: String; let stderr: String }

    /// Runs restic and waits for it without blocking a thread: `waitUntilExit()` would hold one of the
    /// cooperative pool's few threads for the whole run and starve tests that need a free one (task 18).
    private func run(_ restic: URL, _ inv: ResticInvocation, dir: URL, tag: String) async throws -> Result {
        let process = Process()
        process.executableURL = restic
        process.arguments = inv.arguments
        var env = inv.environment
        env["HOME"] = dir.path
        env["PATH"] = "/usr/bin:/bin"
        process.environment = env
        let out = dir.appendingPathComponent("\(tag).out"), err = dir.appendingPathComponent("\(tag).err")
        FileManager.default.createFile(atPath: out.path, contents: nil)
        FileManager.default.createFile(atPath: err.path, contents: nil)
        process.standardOutput = try FileHandle(forWritingTo: out)
        process.standardError = try FileHandle(forWritingTo: err)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            process.terminationHandler = { _ in continuation.resume() }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume(throwing: error)
            }
        }
        return Result(
            status: process.terminationStatus,
            stdout: (try? String(contentsOf: out, encoding: .utf8)) ?? "",
            stderr: (try? String(contentsOf: err, encoding: .utf8)) ?? ""
        )
    }

    private struct Snap: Decodable { let hostname: String; let tags: [String]? }

    /// `bundledResticVersion`, which Copy as restic Command names, is the vendored restic's own (`scripts/fetch-binaries.sh`
    /// pins it): `restic version` prints "restic 0.20.0-restorey.2 compiled with …".
    @Test func theBundledVersionIsTheVendoredResticsOwn() async throws {
        let restic = try TestBinaries.requireRestic()
        let output = try await Tool.run(restic.path, ["version"])
        #expect(output.status == 0)
        #expect(String(decoding: output.stdout, as: UTF8.self).hasPrefix("restic \(bundledResticVersion) "))
    }

    /// The vendored restic is Restorey's build (`scripts/fetch-binaries.sh`, `patches/`): a backup leaves out the
    /// attributes `DefaultExclusions.extendedAttributes` names and keeps every other one. An upstream restic would
    /// ignore the variable and store them all, about 1 GB a backup on a home folder, so this fails if one is swapped in.
    @Test func aBackupLeavesOutTheNamedExtendedAttributes() async throws {
        let restic = try TestBinaries.requireRestic()
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("restorey-accept-xattr-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let helper = dir.appendingPathComponent("fake-helper.sh")
        try "#!/bin/sh\necho test-password-not-a-secret\n".write(to: helper, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)

        func set(_ name: String, _ value: [UInt8], on url: URL) throws {
            let result = value.withUnsafeBytes { setxattr(url.path, name, $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW) }
            if result != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
        func names(of url: URL) -> Set<String> {
            let size = listxattr(url.path, nil, 0, XATTR_NOFOLLOW)
            guard size > 0 else { return [] }
            var buffer = [CChar](repeating: 0, count: size)
            let read = listxattr(url.path, &buffer, size, XATTR_NOFOLLOW)
            guard read > 0 else { return [] }
            return Set(buffer.prefix(read).split(separator: 0).map { String(decoding: $0.map(UInt8.init(bitPattern:)), as: UTF8.self) })
        }
        let excluded = try #require(DefaultExclusions.extendedAttributes.first)
        let container = dir.appendingPathComponent("source/com.example.App", isDirectory: true)
        try fm.createDirectory(at: container, withIntermediateDirectories: true)
        let file = container.appendingPathComponent("a.txt")
        try "hello".write(to: file, atomically: true, encoding: .utf8)
        // On a folder, as macOS keeps it, and on a file; with another attribute beside each, which must survive.
        try set(excluded, [UInt8](repeating: 7, count: 300_000), on: container)
        try set("com.example.keep", Array("folder".utf8), on: container)
        try set(excluded, Array("small".utf8), on: file)
        try set("com.example.keep", Array("file".utf8), on: file)

        let plan = Plan.newHotPlan(
            name: "T", repository: .raw(repository: dir.appendingPathComponent("repo").path, environmentNames: []),
            origin: .created, hostLabel: "testhost", sources: [dir.appendingPathComponent("source").path], exclusions: [],
            now: Date())
        let context = ResticContext(
            cacheDirectory: dir.appendingPathComponent("cache"), helperExecutable: helper,
            credentialsFile: nil, rawEnvironment: [:], homeDirectory: dir)
        let created = try await run(restic, makeInvocation(.initRepository, plan: plan, context: context), dir: dir, tag: "init")
        #expect(created.status == 0, "\(created.stderr)")
        let backup = try await run(restic, makeInvocation(.backup, plan: plan, context: context), dir: dir, tag: "backup")
        #expect(backup.status == 0, "\(backup.stderr)")
        // The 300 KB attribute never reached the repository: the whole backup added less than that.
        struct Summary: Decodable { let message_type: String; let data_added: Int? }
        let added = backup.stdout.split(separator: "\n")
            .compactMap { try? JSONDecoder().decode(Summary.self, from: Data($0.utf8)) }
            .first { $0.message_type == "summary" }?.data_added
        #expect(try #require(added) < 100_000)

        let target = dir.appendingPathComponent("restored")
        var restore = makeInvocation(.snapshots(allHosts: true), plan: plan, context: context)
        restore.arguments = ["restore", "latest", "--cache-dir", dir.appendingPathComponent("cache").path, "--target", target.path]
        let restored = try await run(restic, restore, dir: dir, tag: "restore")
        #expect(restored.status == 0, "\(restored.stderr)")
        let restoredContainer = URL(fileURLWithPath: target.path + container.path, isDirectory: true)
        let restoredFile = URL(fileURLWithPath: target.path + file.path, isDirectory: false)
        #expect(try String(contentsOf: restoredFile, encoding: .utf8) == "hello")
        for url in [restoredContainer, restoredFile] {
            #expect(names(of: url).contains("com.example.keep"), "\(url.lastPathComponent): \(names(of: url))")
            #expect(!names(of: url).contains(excluded), "\(url.lastPathComponent): \(names(of: url))")
        }
    }

    /// The folded file-type patterns (`Plan.fileTypePatterns`, `*.pv[aims]`) leave out exactly what one pattern per
    /// extension did, whatever the case, and nothing else; and restic takes `--no-scan`.
    @Test func foldedFileTypePatternsExcludeTheSameFilesInTheVendoredRestic() async throws {
        let restic = try TestBinaries.requireRestic()
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("restorey-accept-types-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let helper = dir.appendingPathComponent("fake-helper.sh")
        try "#!/bin/sh\necho test-password-not-a-secret\n".write(to: helper, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)

        let source = dir.appendingPathComponent("source")
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        for type in DefaultExclusions.fileTypes {
            try "x".write(to: source.appendingPathComponent("lower.\(type)"), atomically: true, encoding: .utf8)
            try "x".write(to: source.appendingPathComponent("UPPER.\(type.uppercased())"), atomically: true, encoding: .utf8)
        }
        // A bundle folder is left out whole, with what is in it.
        try fm.createDirectory(at: source.appendingPathComponent("Windows.pvm"), withIntermediateDirectories: true)
        try "x".write(to: source.appendingPathComponent("Windows.pvm/disk.bin"), atomically: true, encoding: .utf8)
        // Near misses a careless class would catch.
        let kept = ["keep.txt", "keep.pvz", "keep.pv", "keep.hd", "keep.hdx", "keep.vm", "keep.vmsx", "keeppvm", "keep.pvmm", "keep.vmxff"]
        for name in kept { try "x".write(to: source.appendingPathComponent(name), atomically: true, encoding: .utf8) }

        let plan = Plan.newHotPlan(
            name: "T", repository: .raw(repository: dir.appendingPathComponent("repo").path, environmentNames: []),
            origin: .created, hostLabel: "testhost", sources: [source.path], exclusions: [], now: Date())
        var context = ResticContext(
            cacheDirectory: dir.appendingPathComponent("cache"), helperExecutable: helper,
            credentialsFile: nil, rawEnvironment: [:], homeDirectory: dir)
        let created = try await run(restic, makeInvocation(.initRepository, plan: plan, context: context), dir: dir, tag: "init")
        #expect(created.status == 0, "\(created.stderr)")
        // As a backup after the first runs: with an estimate, so `--no-scan`.
        context.backupEstimate = BackupSize(files: 10, bytes: 10)
        let backup = try await run(restic, makeInvocation(.backup, plan: plan, context: context), dir: dir, tag: "backup")
        #expect(backup.status == 0, "\(backup.stderr)")
        #expect(!backup.stderr.contains("unknown flag"), "\(backup.stderr)")

        var list = makeInvocation(.snapshots(allHosts: true), plan: plan, context: context)
        list.arguments = ["ls", "latest", "--json", "--cache-dir", dir.appendingPathComponent("cache").path]
        let listed = try await run(restic, list, dir: dir, tag: "ls")
        #expect(listed.status == 0, "\(listed.stderr)")
        struct Node: Decodable { let name: String?; let type: String?; let path: String? }
        let names = listed.stdout.split(separator: "\n")
            .compactMap { try? JSONDecoder().decode(Node.self, from: Data($0.utf8)) }
            .filter { $0.type == "file" && ($0.path ?? "").hasPrefix(source.path + "/") }
            .compactMap(\.name)
        #expect(Set(names) == Set(kept), "\(names.sorted())")
    }

    /// restic 0.20.0's minio-go (v7.4.1) merges AWS_CONFIG_FILE, by default `~/.aws/config`, into the credentials it
    /// reads, and a file there it can't parse leaves it with none ("no credentials found", which Restorey reports as the
    /// keychain failing). Restorey's own credentials file must be all restic reads: with a broken `~/.aws/config` in the
    /// home folder, a run against an S3 address nothing listens on gets as far as trying to connect (and is then stopped).
    @Test func theUsersAWSConfigIsNotRead() async throws {
        let port = try freeLocalPort()
        let location = S3Location(
            provider: .s3, endpoint: URL(string: "http://127.0.0.1:\(port)")!, bucket: "bucket", prefix: "mac")
        let repo = try TempRepository(repository: .s3(location))
        defer { repo.remove() }
        let aws = repo.home.appendingPathComponent(".aws")
        try FileManager.default.createDirectory(at: aws, withIntermediateDirectories: true)
        try "[profile broken\naws_access_key_id = \n".write(
            to: aws.appendingPathComponent("config"), atomically: true, encoding: .utf8)
        let credentials = repo.root.appendingPathComponent("credentials")
        try "[restorey-\(repo.planID.uuidString)]\naws_access_key_id = AKIDEXAMPLE\naws_secret_access_key = notasecret\n"
            .write(to: credentials, atomically: true, encoding: .utf8)
        var inv = try repo.invocation(.snapshots(allHosts: true), credentialsFile: credentials)
        TempRepository.withoutRetryLock(&inv)
        // With credentials restic tries the address and retries it for minutes: its first "retrying" line is enough.
        let process = repo.process(inv)
        let tried = Atomic(false)
        let termination = try await process.run { message in
            guard case .unparseable(let line) = message, line.contains("retrying"),
                !tried.exchange(true, ordering: .relaxed)
            else { return }
            Task { await process.interrupt(.cancel, killAfter: .seconds(5)) }
        }
        let triedToConnect = tried.load(ordering: .relaxed)
        #expect(triedToConnect, "\(termination.stderrTail)")
        #expect(!(termination.exitErrorMessage ?? "").contains("no credentials found"), "\(termination.stderrTail)")
    }

    @Test func everyOperationIsAcceptedByTheVendoredRestic() async throws {
        let restic = try TestBinaries.requireRestic()
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("restorey-accept-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        // A fake agent helper: restic runs RESTIC_PASSWORD_COMMAND through the shell.
        let helper = dir.appendingPathComponent("fake-helper.sh")
        try "#!/bin/sh\necho test-password-not-a-secret\n".write(to: helper, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)

        let source = dir.appendingPathComponent("source")
        try fm.createDirectory(at: source.appendingPathComponent("node_modules"), withIntermediateDirectories: true)
        try "hello".write(to: source.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try "skip".write(to: source.appendingPathComponent("node_modules/x.js"), atomically: true, encoding: .utf8)

        let repo = dir.appendingPathComponent("repo")
        var plan = Plan.newHotPlan(
            name: "T", repository: .raw(repository: repo.path, environmentNames: []), origin: .created,
            hostLabel: "testhost", sources: [source.path], exclusions: ["**/node_modules"], now: Date()
        )
        plan.uploadLimitKiB = 100_000
        plan.packSizeMiB = 16 // raw plans default to nil; set explicitly to exercise --pack-size.
        let context = ResticContext(
            cacheDirectory: dir.appendingPathComponent("cache"), helperExecutable: helper,
            credentialsFile: nil, rawEnvironment: [:], homeDirectory: dir
        )

        // Foreign snapshots forget must never touch, seeded by direct restic calls.
        func direct(_ args: [String], tag: String) async throws {
            var inv = makeInvocation(.check, plan: plan, context: context)
            inv.arguments = args
            let r = try await run(restic, inv, dir: dir, tag: tag)
            #expect(r.status == 0, "\(tag): \(r.stderr)")
        }
        let sourcePath = source.path
        let otherTag = "restorey:\(UUID().uuidString)"
        func seed() async throws {
            // Two snapshots of the plan's own group, so keep-1 has something to remove.
            for i in 0..<2 {
                try "v\(i)".write(to: source.appendingPathComponent("b.txt"), atomically: true, encoding: .utf8)
                try await direct(["backup", "--host=testhost", "--tag=restorey:\(plan.id.uuidString)", sourcePath], tag: "own\(i)")
            }
            // (a) other host, same tag; (b) same host, no tag; (c) same host, different Restorey tag.
            try await direct(["backup", "--host=other-mac", "--tag=restorey:\(plan.id.uuidString)", sourcePath], tag: "seed-a")
            try await direct(["backup", "--host=testhost", sourcePath], tag: "seed-b")
            try await direct(["backup", "--host=testhost", "--tag=\(otherTag)", sourcePath], tag: "seed-c")
        }
        plan.retention = Retention(hourly: 1, daily: 1, weekly: 1, monthly: 1)

        let sequence: [(String, ResticOperation)] = [
            ("init", .initRepository),
            ("cat-config", .catConfig),
            ("backup", .backup),
            ("snapshots", .snapshots(allHosts: false)),
            ("snapshots-all", .snapshots(allHosts: true)),
            ("forget-dry", .forget(dryRun: true)),
            ("forget", .forget(dryRun: false)),
            ("forget-preview", .forgetPreview(.beforeAdoption)),
            ("forget-preview-previous", .forgetPreview(.previousFolderLists)),
            // An ID no snapshot has: restic 0.20.0 fails the command and removes nothing (0.19.1 skipped it).
            ("forget-snapshots", .forgetSnapshots(ids: [String(repeating: "0", count: 64)])),
            ("prune", .prune),
            ("check", .check),
            ("check-subset", .check),
            ("stats", .stats),
            ("unlock", .unlock),
        ]
        for (name, op) in sequence {
            if name == "forget" { try await seed() }
            var context = context
            if name == "check-subset" { context.checkReadDataSubset = CheckSubset.argument(1) }
            let inv = makeInvocation(op, plan: plan, context: context)
            let r = try await run(restic, inv, dir: dir, tag: name)
            #expect(!r.stderr.contains("unknown flag"), "\(name): \(r.stderr)")
            #expect(!r.stderr.contains("unknown shorthand"), "\(name): \(r.stderr)")
            #expect(r.status == (name == "forget-snapshots" ? 1 : 0), "\(name) exited \(r.status): \(r.stderr)")
            if name == "backup" {
                #expect(r.stdout.contains("\"message_type\":\"summary\""), "backup produced no JSON summary")
            }
            if name == "forget" {
                let all = try await run(restic, makeInvocation(.snapshots(allHosts: true), plan: plan, context: context),
                                  dir: dir, tag: "after-forget")
                #expect(all.status == 0, "\(all.stderr)")
                // Keep-1 removed the extra snapshots of the plan's own group, but all three
                // foreign snapshots must survive.
                let snaps = try JSONDecoder().decode([Snap].self, from: Data(all.stdout.utf8))
                let own = "restorey:\(plan.id.uuidString)"
                #expect(snaps.contains { $0.hostname == "other-mac" && ($0.tags ?? []).contains(own) }, "(a) lost")
                #expect(snaps.contains { $0.hostname == "testhost" && ($0.tags ?? []).isEmpty }, "(b) lost")
                #expect(snaps.contains { $0.hostname == "testhost" && ($0.tags ?? []) == [otherTag] }, "(c) lost")
                #expect(snaps.filter { $0.hostname == "testhost" && ($0.tags ?? []) == [own] }.count == 1,
                        "own group should be reduced to one snapshot")
            }
            if name == "forget-preview" {
                // One timeline per host and folder list, every tag in it (so untagged snapshots are there), and
                // nothing from the other host.
                let line = r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
                #expect(ForgetReport.isReport(line), "\(r.stdout)")
                let groups = try ForgetReport.groups(from: line)
                #expect(groups.map(\.host) == ["testhost"])
                #expect(groups.allSatisfy { $0.tags.isEmpty && $0.paths == [sourcePath] })
            }
            if name == "forget-preview-previous" {
                let line = r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
                let groups = try ForgetReport.groups(from: line)
                #expect(groups.map(\.tags) == [["restorey:\(plan.id.uuidString)"]], "\(r.stdout)")
                #expect(groups.allSatisfy { $0.paths.isEmpty && $0.host == "testhost" })
            }
            if name == "forget-snapshots" {
                #expect(r.stderr.contains("failed to load snapshot"), "\(r.stderr)")
            }
            if name == "stats" {
                #expect(try StatsSummary.parse(r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)).totalSize > 0)
            }
            if name == "snapshots" || name == "snapshots-all" {
                #expect(r.stdout.contains("\"hostname\":\"testhost\""), "\(name): \(r.stdout)")
                #expect(r.stdout.contains("restorey:\(plan.id.uuidString)"), "\(name): \(r.stdout)")
            }
        }
    }

    private struct Node: Decodable { let struct_type: String?; let path: String? }

    /// Ruling R64: the default folder patterns and file types do what they say under real restic 0.19.1,
    /// for a home folder whose path has glob characters in it (so its escaping is exercised): folder
    /// patterns anchor at the home folder, `*` stands for one component, file types match at any depth,
    /// in any case, and take a matching bundle directory whole. Logs elsewhere are kept.
    /// A restore's invocation under the vendored restic (design of 8 Dec 2026): one item arrives directly under the
    /// target and alone, whatever pattern characters its name holds; everything arrives at its full path.
    @Test func aRestoreBringsBackExactlyTheItemNamed() async throws {
        let restic = try TestBinaries.requireRestic()
        let fm = FileManager.default
        // Resolved, so the snapshot's paths are the ones the test names (`/var` leads to `/private/var`).
        let dir = URL(fileURLWithPath: fm.temporaryDirectory.resolvingSymlinksInPath().path)
            .appendingPathComponent("restorey-accept-restore-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let helper = dir.appendingPathComponent("helper.sh")
        try "#!/bin/sh\necho test-password-not-a-secret\n".write(to: helper, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)
        let source = dir.appendingPathComponent("source/d")
        try fm.createDirectory(at: source.appendingPathComponent("sub"), withIntermediateDirectories: true)
        let odd = #"we[i]rd *?\ é.txt"#
        try "odd".write(to: source.appendingPathComponent(odd), atomically: true, encoding: .utf8)
        try "plain".write(to: source.appendingPathComponent("weird.txt"), atomically: true, encoding: .utf8)
        try "i".write(to: source.appendingPathComponent("i"), atomically: true, encoding: .utf8)
        try "x".write(to: source.appendingPathComponent("sub/x"), atomically: true, encoding: .utf8)
        let extra = dir.appendingPathComponent("source/e")
        try fm.createDirectory(at: extra, withIntermediateDirectories: true)
        try "h".write(to: extra.appendingPathComponent("$HOME.txt"), atomically: true, encoding: .utf8)
        try "t".write(to: extra.appendingPathComponent("trail "), atomically: true, encoding: .utf8)
        try "other i".write(to: extra.appendingPathComponent("i"), atomically: true, encoding: .utf8)

        let plan = Plan.newHotPlan(
            name: "T", repository: .raw(repository: dir.appendingPathComponent("repo").path, environmentNames: []),
            origin: .created, hostLabel: "testhost", sources: [source.deletingLastPathComponent().path], exclusions: [], now: Date())
        var context = ResticContext(
            cacheDirectory: dir.appendingPathComponent("cache"), helperExecutable: helper,
            credentialsFile: nil, rawEnvironment: [:], homeDirectory: dir)
        for (name, op) in [("init", ResticOperation.initRepository), ("backup", .backup)] {
            let r = try await run(restic, makeInvocation(op, plan: plan, context: context), dir: dir, tag: name)
            #expect(r.status == 0, "\(name): \(r.stderr)")
        }
        let listed = try await run(
            restic, makeInvocation(.snapshots(allHosts: false), plan: plan, context: context), dir: dir, tag: "snapshots")
        struct Listed: Decodable { let id: String }
        let id = try #require(try JSONDecoder().decode([Listed].self, from: Data(listed.stdout.utf8)).first?.id)

        func restore(_ path: String?, into name: String) async throws -> URL {
            try await restoreSeveral(path.map { [$0] } ?? [], into: name)
        }
        func restoreSeveral(_ paths: [String], into name: String) async throws -> URL {
            let target = dir.appendingPathComponent(name)
            context.restoreTarget = target
            let selection = try #require(RestoreSelection(snapshotID: id, paths: paths))
            context.restoreSelection = selection
            let r = try await run(restic, makeInvocation(.restore(selection.items), plan: plan, context: context), dir: dir, tag: name)
            #expect(r.status == 0, "\(name): \(r.stderr)")
            #expect(!r.stderr.contains("unknown flag"), "\(name): \(r.stderr)")
            return target
        }
        func contents(_ url: URL) throws -> [String] {
            try fm.subpathsOfDirectory(atPath: url.path).sorted()
        }

        let file = try await restore(source.appendingPathComponent(odd).path, into: "one-file")
        #expect(try contents(file) == [odd])
        #expect(try String(contentsOf: file.appendingPathComponent(odd), encoding: .utf8) == "odd")

        let folder = try await restore(source.appendingPathComponent("sub").path, into: "one-folder")
        #expect(try contents(folder) == ["sub", "sub/x"])

        // Several: each below the folder they share, so two of one name can't collide; names a pattern file would
        // mangle (`$HOME`, a trailing space) arrive exactly; one the backup doesn't hold is left out without a word.
        let shared = source.deletingLastPathComponent()
        let several = try await restoreSeveral(
            [source.path + "/sub/x", source.path + "/i", shared.path + "/e/$HOME.txt", shared.path + "/e/trail ", shared.path + "/e/i",
             source.path + "/nope"],
            into: "several")
        #expect(try contents(several) == ["d", "d/i", "d/sub", "d/sub/x", "e", "e/$HOME.txt", "e/i", "e/trail "].sorted())
        #expect(try String(contentsOf: several.appendingPathComponent("e/i"), encoding: .utf8) == "other i")

        let everything = try await restore(nil, into: "everything")
        let full = everything.appendingPathComponent(String(source.path.dropFirst()))
        #expect(try contents(full) == ["i", "sub", "sub/x", odd, "weird.txt"].sorted())
    }

    @Test func defaultExclusionsMatchUnderRealRestic() async throws {
        let restic = try TestBinaries.requireRestic()
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("restorey-excl-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let helper = dir.appendingPathComponent("fake-helper.sh")
        try "#!/bin/sh\necho test-password-not-a-secret\n".write(to: helper, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)

        let home = dir.appendingPathComponent("ho[m]e*?")
        let kept = [
            "keep.txt", "Docs/notes.log", "Library/Containers/com.foo/Data/Documents/keep.txt",
            "Library/Mail/V10/MailData/Messages/1.emlx", "Library/Metadata/keep.txt",
            "Library/Application Support/BeeperTexts/account.db", "Library/Application Support/BeeperTexts/logs.txt",
        ]
        let excluded = [
            "Library/Caches/c.bin", "Library/Logs/l.log", "Library/Containers/com.foo/Data/Library/Caches/x",
            "Library/Group Containers/group.foo/Library/Caches/y", "Library/Mail/V10/MailData/Envelope Index-wal",
            "Library/Application Support/FileProvider/ABC/wharf/t", "Library/Developer/CoreSimulator/d",
            "a/b/node_modules/x.js", "Docs/Installer.DMG", "VMs/Windows.pvm/disk.bin", "VMs/old.vmdk", ".cache/z",
            "Library/Application Support/BeeperTexts/worker-log.log",
            "Library/Application Support/BeeperTexts/worker-log.log.1",
            "Library/Application Support/BeeperTexts/logs/renderer/r.log",
            "Library/Application Support/BeeperTexts/logs-1777867818290/x.log",
        ]
        for relative in kept + excluded {
            let url = home.appendingPathComponent(relative)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try relative.write(to: url, atomically: true, encoding: .utf8)
        }

        let plan = Plan.newHotPlan(
            name: "T", repository: .raw(repository: dir.appendingPathComponent("repo").path, environmentNames: []),
            origin: .created, hostLabel: "testhost", sources: [home.path],
            exclusions: DefaultExclusions.paths(home: home), now: Date())
        #expect(plan.fileTypeExclusions == DefaultExclusions.fileTypes)
        #expect(plan.oneFileSystem)
        let context = ResticContext(
            cacheDirectory: dir.appendingPathComponent("cache"), helperExecutable: helper,
            credentialsFile: nil, rawEnvironment: [:], homeDirectory: dir)
        for (name, op) in [("init", ResticOperation.initRepository), ("backup", .backup)] {
            let r = try await run(restic, makeInvocation(op, plan: plan, context: context), dir: dir, tag: name)
            #expect(r.status == 0, "\(name) exited \(r.status): \(r.stderr)")
        }
        var ls = makeInvocation(.check, plan: plan, context: context)
        ls.arguments = ["ls", "--json", "latest"]
        let listed = try await run(restic, ls, dir: dir, tag: "ls")
        #expect(listed.status == 0, "\(listed.stderr)")
        let paths = Set(listed.stdout.split(separator: "\n").compactMap { line -> String? in
            guard let node = try? JSONDecoder().decode(Node.self, from: Data(line.utf8)),
                node.struct_type == "node", let path = node.path, path.hasPrefix(home.path + "/")
            else { return nil }
            return String(path.dropFirst(home.path.count + 1))
        })
        for relative in kept { #expect(paths.contains(relative), "\(relative) should be backed up") }
        for relative in excluded { #expect(!paths.contains(relative), "\(relative) should be excluded") }
        #expect(!paths.contains("VMs/Windows.pvm"), "a .pvm bundle directory is excluded whole")
    }

    // MARK: Items marked not for backup

    /// Backs up `source` to a fresh local repository and lists the latest snapshot's paths, relative to `source`.
    /// `skip` turns on the skip, with `keep` as the "Back up anyway" entries; returns the paths and the report file's bytes.
    private func backUpMarked(
        restic: URL, dir: URL, source: URL, skip: Bool, keep: [String]
    ) async throws -> (paths: Set<String>, report: Data) {
        let fm = FileManager.default
        let helper = dir.appendingPathComponent("fake-helper.sh")
        if !fm.fileExists(atPath: helper.path) {
            try "#!/bin/sh\necho test-password-not-a-secret\n".write(to: helper, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)
        }
        let tag = skip ? "on" : "off"
        let keepFile = dir.appendingPathComponent("keep-\(tag).bin")
        let reportFile = dir.appendingPathComponent("report-\(tag).bin")
        try MarkedNotForBackup.keepFileData(keep).write(to: keepFile)
        // Created empty and private by the caller: restic only appends to it.
        #expect(fm.createFile(atPath: reportFile.path, contents: nil, attributes: [.posixPermissions: 0o600]))

        var plan = Plan.newHotPlan(
            name: "T", repository: .raw(repository: dir.appendingPathComponent("repo-\(tag)").path, environmentNames: []),
            origin: .created, hostLabel: "testhost", sources: [source.path], exclusions: [], now: Date())
        plan.skipsItemsMarkedNotForBackup = skip
        var context = ResticContext(
            cacheDirectory: dir.appendingPathComponent("cache-\(tag)"), helperExecutable: helper,
            credentialsFile: nil, rawEnvironment: [:], homeDirectory: dir)
        context.markedKeepFile = keepFile
        context.markedReportFile = reportFile
        for (name, op) in [("init", ResticOperation.initRepository), ("backup", .backup)] {
            let r = try await run(restic, makeInvocation(op, plan: plan, context: context), dir: dir, tag: "\(tag)-\(name)")
            #expect(r.status == 0, "\(name) exited \(r.status): \(r.stderr)")
        }
        var ls = makeInvocation(.check, plan: plan, context: context)
        ls.arguments = ["ls", "--json", "latest"]
        let listed = try await run(restic, ls, dir: dir, tag: "\(tag)-ls")
        #expect(listed.status == 0, "\(listed.stderr)")
        let paths = Set(listed.stdout.split(separator: "\n").compactMap { line -> String? in
            guard let node = try? JSONDecoder().decode(Node.self, from: Data(line.utf8)),
                node.struct_type == "node", let path = node.path, path.hasPrefix(source.path + "/")
            else { return nil }
            return String(path.dropFirst(source.path.count + 1))
        })
        return (paths, (try? Data(contentsOf: reportFile)) ?? Data())
    }

    private func setMark(_ value: [UInt8], on path: String) throws {
        let result = value.withUnsafeBytes {
            setxattr(path, MarkedNotForBackup.attributeName, $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW)
        }
        if result != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    /// The vendored restic (`patches/restic-0.20.0-restorey.2.patch`) skips items whose
    /// `com.apple.metadata:com_apple_backup_excludeItem` is `com.apple.backupd` as it walks, honours "Back up anyway"
    /// entries (an item is kept when an entry is it, is inside it, or is held by it), leaves other values alone, and
    /// reports each skipped item. The tree is the patch's own `TestRejectMarked`, with `raw.txt` marked with raw bytes
    /// instead of a plist. `holder` is marked and holds the entry `holder/wanted`, so it is kept, and its other
    /// children are backed up unless marked themselves: `holder/other.txt` is, so it is skipped and reported.
    @Test func markedItemsAreSkippedByTheVendoredRestic() async throws {
        let restic = try TestBinaries.requireRestic()
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("restorey-marked-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        let source = dir.appendingPathComponent("source")
        for relative in [
            "plain.txt", "marked.txt", "raw.txt", "mobile.txt", "dir/inner.txt", "kept/x.txt", "holder/wanted/w.txt",
            "holder/other.txt",
        ] {
            let url = source.appendingPathComponent(relative)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try relative.write(to: url, atomically: true, encoding: .utf8)
        }
        let plist = { (value: String) throws -> [UInt8] in
            [UInt8](try PropertyListSerialization.data(fromPropertyList: value, format: .binary, options: 0))
        }
        let backupd = try plist("com.apple.backupd")
        for relative in ["marked.txt", "dir", "kept", "holder", "holder/other.txt"] {
            do { try setMark(backupd, on: source.appendingPathComponent(relative).path) } catch {
                Issue.record("extended attributes are not available here: \(error)")
                return
            }
        }
        try setMark(try plist("com.apple.MobileBackup"), on: source.appendingPathComponent("mobile.txt").path)
        try setMark(Array("com.apple.backupd".utf8), on: source.appendingPathComponent("raw.txt").path)

        let keep = [source.appendingPathComponent("kept/x.txt").path, source.appendingPathComponent("holder/wanted").path]
        let on = try await backUpMarked(restic: restic, dir: dir, source: source, skip: true, keep: keep)
        for relative in ["plain.txt", "mobile.txt", "kept/x.txt", "holder/wanted/w.txt"] {
            #expect(on.paths.contains(relative), "\(relative) should be backed up")
        }
        for relative in ["marked.txt", "raw.txt", "dir", "dir/inner.txt", "holder/other.txt"] {
            #expect(!on.paths.contains(relative), "\(relative) should be skipped")
        }
        // The scanner runs too (no `--no-scan`) and walks the same tree, but only the backup's own walk writes the
        // report: each skipped item is listed exactly once.
        let reported = on.report.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
        let expected = Set(["marked.txt", "raw.txt", "dir", "holder/other.txt"].map { source.appendingPathComponent($0).path })
        #expect(reported.count == 4, "\(reported)")
        #expect(Set(reported) == expected, "\(reported)")

        // The same tree with the skip off: every path, and nothing reported.
        let off = try await backUpMarked(restic: restic, dir: dir, source: source, skip: false, keep: keep)
        for relative in [
            "plain.txt", "marked.txt", "raw.txt", "mobile.txt", "dir", "dir/inner.txt", "kept", "kept/x.txt", "holder",
            "holder/wanted/w.txt", "holder/other.txt",
        ] {
            #expect(off.paths.contains(relative), "\(relative) should be backed up with the skip off")
        }
        #expect(off.report.isEmpty)
    }

    /// A source that carries the mark itself is the person's own choice and is backed up whole; nothing is reported.
    @Test func aMarkedSourceIsBackedUpWhole() async throws {
        let restic = try TestBinaries.requireRestic()
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("restorey-marked-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let source = dir.appendingPathComponent("source")
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        try "inside".write(to: source.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        let backupd = [UInt8](try PropertyListSerialization.data(fromPropertyList: "com.apple.backupd", format: .binary, options: 0))
        do { try setMark(backupd, on: source.path) } catch {
            Issue.record("extended attributes are not available here: \(error)")
            return
        }
        let result = try await backUpMarked(restic: restic, dir: dir, source: source, skip: true, keep: [])
        #expect(result.paths.contains("a.txt"))
        #expect(result.report.isEmpty)
    }

    /// restic saves each pack file that holds folder listings into its cache as it uploads it, so the pack files a
    /// backup adds to `<cache>/<repository id>/data` are the listings it stored (`CachePacks`). Their size is the sum
    /// of the folders' `metadata_size_in_repo` plus a little per-pack overhead (headers), and an unchanged tree adds
    /// next to nothing. This is the test that catches restic changing how it caches.
    @Test func cacheGainsTheBackupsFolderListings() async throws {
        let restic = try TestBinaries.requireRestic()
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("restorey-accept-listings-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let helper = dir.appendingPathComponent("fake-helper.sh")
        try "#!/bin/sh\necho test-password-not-a-secret\n".write(to: helper, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)

        let source = dir.appendingPathComponent("source")
        for folder in 0..<200 {
            for file in 0..<3 {
                let url = source.appendingPathComponent("folder-\(folder)/file-\(file).txt")
                try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try "folder \(folder) file \(file)".write(to: url, atomically: true, encoding: .utf8)
            }
        }
        let plan = Plan.newHotPlan(
            name: "T", repository: .raw(repository: dir.appendingPathComponent("repo").path, environmentNames: []),
            origin: .created, hostLabel: "testhost", sources: [source.path], exclusions: [], now: Date())
        let cache = dir.appendingPathComponent("cache")
        let context = ResticContext(
            cacheDirectory: cache, helperExecutable: helper,
            credentialsFile: nil, rawEnvironment: [:], homeDirectory: dir)
        let created = try await run(restic, makeInvocation(.initRepository, plan: plan, context: context), dir: dir, tag: "init")
        #expect(created.status == 0, "\(created.stderr)")
        let config = try await run(restic, makeInvocation(.catConfig, plan: plan, context: context), dir: dir, tag: "config")
        #expect(config.status == 0, "\(config.stderr)")
        let id = try #require(RepositoryConfig.id(fromCatConfig: config.stdout), "\(config.stdout)")
        let data = CachePacks.dataFolder(cacheDirectory: cache, repositoryID: id)

        struct Line: Decodable { let message_type: String; let action: String?; let metadata_size_in_repo: Int64? }
        func listingsStored(_ output: String) -> Int64 {
            output.split(separator: "\n")
                .compactMap { try? JSONDecoder().decode(Line.self, from: Data($0.utf8)) }
                .filter { $0.message_type == "verbose_status" && ["new", "modified"].contains($0.action ?? "") }
                .reduce(0) { $0 + ($1.metadata_size_in_repo ?? 0) }
        }

        let before = try #require(CachePacks.list(data))
        let first = try await run(restic, makeInvocation(.backup, plan: plan, context: context), dir: dir, tag: "backup1")
        #expect(first.status == 0, "\(first.stderr)")
        let middle = try #require(CachePacks.list(data))
        let stored = CachePacks.storedBytes(before: before, after: middle)
        let listings = listingsStored(first.stdout)
        #expect(listings > 0)
        #expect(stored > 0)
        #expect(stored >= listings, "stored \(stored), listings \(listings)")
        #expect(stored <= listings + 65_536, "stored \(stored), listings \(listings)")

        let second = try await run(restic, makeInvocation(.backup, plan: plan, context: context), dir: dir, tag: "backup2")
        #expect(second.status == 0, "\(second.stderr)")
        let after = try #require(CachePacks.list(data))
        #expect(CachePacks.storedBytes(before: middle, after: after) < 4_096)
    }
}
