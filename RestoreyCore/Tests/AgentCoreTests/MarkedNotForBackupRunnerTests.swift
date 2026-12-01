import Foundation
import Testing
import TestSupport
@testable import AgentCore
import RestoreyCore

/// Items apps mark as not for backup in the runner (spec 2026-11-27-marked-items-in-restic): the vendored restic skips
/// them as it walks, told by `RESTIC_BACKUP_SKIP_MARKED=1`, keeps the plan's "Back up anyway" entries from a file the
/// agent writes, and reports each item it skipped to a second file the agent reads back for the record's count. Both
/// files go however the step ends. The source's items are marked with the real attribute, and real restic runs.
@Suite(.runsRestic)
struct MarkedNotForBackupRunnerTests {
    /// Time Machine's mark, `com.apple.backupd` as a binary property list, as `tmutil addexclusion` writes it.
    private static func mark(_ path: String) throws {
        let value = [UInt8](try PropertyListSerialization.data(fromPropertyList: "com.apple.backupd", format: .binary, options: 0))
        let result = value.withUnsafeBytes {
            setxattr(path, MarkedNotForBackup.attributeName, $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW)
        }
        if result != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    /// A source with `keep/a.txt`, `cache/b.txt` and `cache/inner/c.txt`, with `cache` marked. Returns `cache`'s path.
    @discardableResult
    private static func markedSource(_ f: RunnerFixture) throws -> String {
        for name in ["keep", "cache/inner"] {
            try FileManager.default.createDirectory(
                at: f.source.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        try f.write("keep/a.txt", "a")
        try f.write("cache/b.txt", "b")
        try f.write("cache/inner/c.txt", "c")
        let cache = f.source.appendingPathComponent("cache").path
        try mark(cache)
        return cache
    }

    /// Paths in the latest snapshot, relative to the source.
    private static func latestPaths(_ f: RunnerFixture) async throws -> Set<String> {
        // Run directly: `ResticProcess` keeps only the message type of `ls`'s "node" lines.
        let invocation = makeInvocation(.check, plan: await f.plan(), context: f.context())
        let process = Process()
        process.executableURL = f.restic
        process.arguments = ["ls", "--json", "latest"]
        var environment = invocation.environment
        environment["HOME"] = f.home.path
        process.environment = environment
        let output = f.root.appendingPathComponent("ls-\(UUID().uuidString).out")
        FileManager.default.createFile(atPath: output.path, contents: nil)
        process.standardOutput = try FileHandle(forWritingTo: output)
        process.standardError = FileHandle.nullDevice
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            process.terminationHandler = { _ in continuation.resume() }
            do { try process.run() } catch {
                process.terminationHandler = nil
                continuation.resume(throwing: error)
            }
        }
        let lines = try String(contentsOf: output, encoding: .utf8).split(separator: "\n").map(String.init)
        struct Node: Decodable { let path: String? }
        let prefix = f.source.path + "/"
        return Set(lines.compactMap { line -> String? in
            guard let path = (try? JSONDecoder().decode(Node.self, from: Data(line.utf8)))?.path, path.hasPrefix(prefix)
            else { return nil }
            return String(path.dropFirst(prefix.count))
        })
    }

    private static func filesLeft(_ f: RunnerFixture) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: f.dependencies.notForBackupDirectory.path)) ?? []).sorted()
    }

    private static func runLog(_ f: RunnerFixture, _ record: RunRecord) throws -> String {
        try String(contentsOf: f.logs.appendingPathComponent(record.logFile), encoding: .utf8)
    }

    @Test func markedItemsAreSkippedCountedAndTheirFilesRemoved() async throws {
        let f = try await RunnerFixture.make()
        defer { f.remove() }
        let cache = try Self.markedSource(f)

        let record = try await f.runner.runBackup(planID: f.planID, trigger: .scheduled)
        guard case .success = record.outcome else {
            Issue.record("expected success, got \(record.outcome)")
            return
        }
        // restic reports `cache` only: a skipped folder's contents are never reached.
        #expect(record.markedNotForBackupSkipped == 1)
        #expect(await f.history().recent.first { $0.id == record.id }?.markedNotForBackupSkipped == 1)
        let paths = try await Self.latestPaths(f)
        #expect(paths.contains("keep/a.txt"))
        #expect(!paths.contains("cache"))
        #expect(!paths.contains { $0.hasPrefix("cache/") })
        #expect(Self.filesLeft(f).isEmpty, "both files are removed after the run")
        let log = try Self.runLog(f, record)
        #expect(log.contains("Skipped 1 item apps mark as not for backup: \(cache)"))
        #expect(log.contains("RESTIC_BACKUP_SKIP_MARKED=1"))
        #expect(!log.contains("--exclude-file"))

        // The first backup ran restic's scanner, which skips the item too but never reports it; the second, with the
        // first to go by, runs with `--no-scan`. Both count the one item.
        try f.write("keep/d.txt", "d")
        let second = try await f.runner.runBackup(planID: f.planID, trigger: .scheduled)
        #expect(try Self.runLog(f, second).contains("--no-scan"))
        #expect(second.markedNotForBackupSkipped == 1)
        #expect(try await Self.latestPaths(f).contains("keep/d.txt"))
    }

    @Test func aPlanThatIncludesThemPassesNothingAndRecordsNothing() async throws {
        let f = try await RunnerFixture.make(change: { $0.skipsItemsMarkedNotForBackup = false })
        defer { f.remove() }
        try Self.markedSource(f)

        let record = try await f.runner.runBackup(planID: f.planID, trigger: .scheduled)
        #expect(record.markedNotForBackupSkipped == nil)
        #expect(try await Self.latestPaths(f).contains("cache/b.txt"))
        let log = try Self.runLog(f, record)
        #expect(!log.contains("RESTIC_BACKUP_SKIP_MARKED"))
        #expect(!log.contains("apps mark as not for backup"))
        #expect(Self.filesLeft(f).isEmpty)
    }

    @Test func aBackUpAnywayEntryIsBackedUpAndTheCountIsZero() async throws {
        let f = try await RunnerFixture.make()
        defer { f.remove() }
        let cache = try Self.markedSource(f)
        try await f.updatePlan { $0.backUpAnyway = [cache] }

        let record = try await f.runner.runBackup(planID: f.planID, trigger: .scheduled)
        guard case .success = record.outcome else {
            Issue.record("expected success, got \(record.outcome)")
            return
        }
        #expect(record.markedNotForBackupSkipped == 0)
        let paths = try await Self.latestPaths(f)
        #expect(paths.contains("cache/b.txt"))
        #expect(paths.contains("cache/inner/c.txt"))
        let log = try Self.runLog(f, record)
        #expect(log.contains("RESTIC_BACKUP_SKIP_MARKED=1"))
        #expect(!log.contains("apps mark as not for backup:"), "no line when nothing was skipped")
        #expect(Self.filesLeft(f).isEmpty)
    }

    /// The first ten skipped items are named, then how many more.
    @Test func theLogLineNamesTenItemsThenCountsTheRest() async throws {
        let f = try await RunnerFixture.make()
        defer { f.remove() }
        for index in 0..<12 {
            let name = String(format: "m%02d.txt", index)
            try f.write(name, name)
            try Self.mark(f.source.appendingPathComponent(name).path)
        }
        try f.write("plain.txt", "p")

        let record = try await f.runner.runBackup(planID: f.planID, trigger: .scheduled)
        #expect(record.markedNotForBackupSkipped == 12)
        let line = try #require(try Self.runLog(f, record).split(separator: "\n").first { $0.contains("Skipped 12 items") })
        #expect(line.contains("Skipped 12 items apps mark as not for backup: "))
        #expect(line.hasSuffix(", and 2 more"))
        #expect(line.components(separatedBy: f.source.path + "/m").count - 1 == 10, "ten paths are named")
    }

    @Test func theFilesAreRemovedAfterAFailure() async throws {
        let f = try await RunnerFixture.make()
        defer { f.remove() }
        try Self.markedSource(f)
        try "not-the-password".write(to: f.passwordFile, atomically: true, encoding: .utf8)

        let record = try await f.runner.runBackup(planID: f.planID, trigger: .scheduled)
        #expect(record.outcome == .wrongPassword)
        #expect(record.markedNotForBackupSkipped == nil)
        #expect(try Self.runLog(f, record).contains("RESTIC_BACKUP_SKIP_MARKED=1"), "the files were passed")
        #expect(Self.filesLeft(f).isEmpty)
    }

    /// The backup is paused while restic runs (a stand-in that copies the keep file it was given, then sleeps): both
    /// files existed while restic ran, and are gone once the step has ended.
    @Test func theFilesAreRemovedAfterAnInterruption() async throws {
        let restic = try ResticBinary.require()
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("restorey-marked-stub-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let seen = scratch.appendingPathComponent("seen")
        let wrapper = scratch.appendingPathComponent("restic.sh")
        try """
            #!/bin/sh
            if [ "$1" = backup ]; then
              cp "$RESTIC_BACKUP_MARKED_KEEP_FILE" '\(seen.path)'
              echo '{"message_type":"status","percent_done":0.1,"total_files":1,"files_done":0,"total_bytes":1,"bytes_done":0}'
              exec /bin/sleep 30
            fi
            exec '\(restic.path)' "$@"

            """.write(to: wrapper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wrapper.path)

        let f = try await RunnerFixture.make(executable: wrapper, gracePeriod: .seconds(2))
        defer { f.remove() }
        let cache = try Self.markedSource(f)
        try await f.updatePlan { $0.backUpAnyway = [cache + "/inner"] }

        let run = Task { try await f.runner.runBackup(planID: f.planID, trigger: .scheduled) }
        try await f.waitForPhase { $0.progress != nil }
        let id = f.planID.uuidString
        #expect(Self.filesLeft(f) == ["\(id)-keep", "\(id)-report"], "both files exist while restic runs")
        // Each file is this user's alone, in a folder that is too.
        let folder = f.dependencies.notForBackupDirectory
        let folderMode = try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions]
        #expect((folderMode as? Int) == 0o700)
        for name in ["\(id)-keep", "\(id)-report"] {
            let mode = try FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(name).path)[.posixPermissions]
            #expect((mode as? Int) == 0o600, "\(name)")
        }
        _ = try await f.state.pause(f.planID, for: .oneHour)
        let record = try await run.value
        #expect(record.outcome == .paused)
        #expect(record.markedNotForBackupSkipped == nil)
        #expect(Self.filesLeft(f).isEmpty)
        #expect(try Data(contentsOf: seen) == MarkedNotForBackup.keepFileData([cache + "/inner"]))
    }

    /// A report that can't be read after restic finishes leaves the count unknown (nil, not zero) and says why in the
    /// agent's log; the backup itself still succeeds, with the marked item skipped. The stub runs the real restic, then
    /// removes the report before it exits.
    @Test func aReportThatCantBeReadLeavesTheCountUnknown() async throws {
        let restic = try ResticBinary.require()
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("restorey-marked-stub-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let wrapper = scratch.appendingPathComponent("restic.sh")
        try """
            #!/bin/sh
            if [ "$1" = backup ]; then
              '\(restic.path)' "$@"
              status=$?
              rm -f "$RESTIC_BACKUP_MARKED_REPORT_FILE"
              exit $status
            fi
            exec '\(restic.path)' "$@"

            """.write(to: wrapper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wrapper.path)

        let f = try await RunnerFixture.make(executable: wrapper)
        defer { f.remove() }
        try Self.markedSource(f)

        let record = try await f.runner.runBackup(planID: f.planID, trigger: .scheduled)
        guard case .success = record.outcome else {
            Issue.record("expected success, got \(record.outcome)")
            return
        }
        #expect(record.markedNotForBackupSkipped == nil)
        #expect(!(try await Self.latestPaths(f)).contains("cache"))
        #expect(!(try Self.runLog(f, record)).contains("apps mark as not for backup:"))
        let prefix = "Couldn’t read restic’s report of the items apps mark as not for backup for plan "
            + "\(f.planID.uuidString), so this backup doesn’t count them: "
        #expect(f.agentLog.value.contains { $0.hasPrefix(prefix) }, "\(f.agentLog.value)")
        #expect(Self.filesLeft(f).isEmpty)
    }

    /// A keep file that can't be written backs up everything marked, the safe direction, and says why in the agent's
    /// log. The folder is under one that is read-only (0500), so it can't be made.
    @Test func aKeepFileThatCantBeWrittenBacksUpEverything() async throws {
        let locked = FileManager.default.temporaryDirectory
            .appendingPathComponent("restorey-marked-locked-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: locked.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path)
            try? FileManager.default.removeItem(at: locked)
        }
        let f = try await RunnerFixture.make(notForBackupDirectory: locked.appendingPathComponent("not-for-backup"))
        defer { f.remove() }
        try Self.markedSource(f)

        let record = try await f.runner.runBackup(planID: f.planID, trigger: .scheduled)
        guard case .success = record.outcome else {
            Issue.record("expected success, got \(record.outcome)")
            return
        }
        #expect(record.markedNotForBackupSkipped == nil)
        #expect(try await Self.latestPaths(f).contains("cache/b.txt"))
        #expect(!(try Self.runLog(f, record)).contains("RESTIC_BACKUP_SKIP_MARKED"))
        let suffix = "so this backup of plan \(f.planID.uuidString) includes the items apps mark as not for backup"
        #expect(f.agentLog.value.contains { $0.hasSuffix(suffix) })
    }

    @Test func filesLeftByAnAgentThatDiedAreRemovedAtTheNextStart() async throws {
        let f = try await RunnerFixture.make()
        defer { f.remove() }
        let folder = f.dependencies.notForBackupDirectory
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let id = f.planID.uuidString
        try Data("/x\0".utf8).write(to: folder.appendingPathComponent("\(id)-keep"))
        try Data().write(to: folder.appendingPathComponent("\(id)-report"))

        let (_, runner) = await f.reloaded()
        await runner.recoverAfterStart()
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }
}
