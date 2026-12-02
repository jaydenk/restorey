import Foundation
import Testing
import TestSupport
@testable import AgentCore
import RestoreyCore

/// The folder-listings check in the runner (spec 2026-11-30-folder-listings-check): each backup that made a snapshot
/// records the bytes of folder listings it stored, measured from what restic's cache for the repository gained, and
/// whether they were unusually large for the plan. Real restic runs against a local repository with a temporary cache.
@Suite(.runsRestic)
struct ListingsRunnerTests {
    /// A tree of `count` folders, each holding one small file, under `name` in the source.
    static func addFolders(_ f: RunnerFixture, _ name: String, count: Int = 20) throws {
        for index in 0..<count {
            let folder = f.source.appendingPathComponent("\(name)/f\(index)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try "\(name) \(index)".write(to: folder.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        }
    }

    /// The repository ID as `restic cat config` gives it, run straight through `ResticProcess`.
    static func catConfigID(_ f: RunnerFixture) async throws -> String {
        let lines = Locked<[String]>([])
        let plan = await f.plan()
        let termination = try await ResticProcess(
            executable: f.restic, invocation: makeInvocation(.catConfig, plan: plan, context: f.context()),
            planID: plan.id, supervisor: SupervisedProcesses(), homeDirectory: f.home
        ).run { message in
            if case .unparseable(let line) = message { lines.mutate { $0.append(line) } }
        }
        #expect(termination.exitCode == 0, "cat config: \(termination.stderrTail)")
        return try #require(RepositoryConfig.id(fromCatConfig: lines.value.joined(separator: "\n")))
    }

    static func runLogLines(_ f: RunnerFixture, _ record: RunRecord) throws -> [String] {
        // Each line is stamped: "<timestamp> <text>".
        try String(contentsOf: f.logs.appendingPathComponent(record.logFile), encoding: .utf8)
            .split(separator: "\n").map { line in line.split(separator: " ", maxSplits: 1).last.map(String.init) ?? "" }
    }

    static func stored(_ f: RunnerFixture, _ record: RunRecord) async -> RunRecord? {
        await f.history().recent.first { $0.id == record.id }
    }

    /// The cache folder for the repository the fixture's plan backs up to.
    static func cacheFolder(_ f: RunnerFixture) async throws -> URL {
        f.cache.appendingPathComponent(try #require(await f.history().repositoryID), isDirectory: true)
    }

    @Test func aBackupRecordsTheListingsItStored() async throws {
        let f = try await RunnerFixture.make()
        defer { f.remove() }
        try Self.addFolders(f, "one")

        // The ID is read after the first backup, so that one has no figure; the measuring starts from the next.
        let first = try await f.runner.runBackup(planID: f.planID, trigger: .scheduled)
        guard case .success = first.outcome else {
            Issue.record("expected success, got \(first.outcome)")
            return
        }
        #expect(first.listingsStored == nil)
        #expect(first.listingsGrowth == nil)
        #expect(!(try Self.runLogLines(f, first).contains { $0.hasPrefix("Folder listings stored: ") }))
        #expect(await f.history().repositoryID == (try await Self.catConfigID(f)))

        try Self.addFolders(f, "two")
        let second = try await f.runner.runBackup(planID: f.planID, trigger: .scheduled)
        let bytes = try #require(second.listingsStored)
        #expect(bytes > 0)
        #expect(!second.isFirstBackup)
        #expect(second.listingsGrowth == nil)
        let kept = try #require(await Self.stored(f, second))
        #expect(kept.listingsStored == bytes)
        let line = try #require(try Self.runLogLines(f, second).first { $0.hasPrefix("Folder listings stored: ") })
        #expect(line == "Folder listings stored: \(DisplayFormat.size(bytes, locale: Locale(identifier: "en_AU")))")
    }

    @Test func theIDIsReadOnce() async throws {
        let calls = FileManager.default.temporaryDirectory.appendingPathComponent("restorey-calls-\(UUID().uuidString)")
        let wrapper = FileManager.default.temporaryDirectory.appendingPathComponent("restorey-wrapper-\(UUID().uuidString).sh")
        defer {
            try? FileManager.default.removeItem(at: calls)
            try? FileManager.default.removeItem(at: wrapper)
        }
        try """
            #!/bin/sh
            printf '%s\\n' "$1 $2" >> '\(calls.path)'
            exec '\(try ResticBinary.require().path)' "$@"

            """.write(to: wrapper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wrapper.path)
        func subcommands() -> [String] {
            ((try? String(contentsOf: calls, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        }
        let f = try await RunnerFixture.make(executable: wrapper)
        defer { f.remove() }
        try Self.addFolders(f, "one")
        let setUp = subcommands().count

        _ = try await f.runner.runBackup(planID: f.planID, trigger: .scheduled)
        let first = Array(subcommands().dropFirst(setUp))
        // After the backup, never before it: a networked `cat config` before a backup would refuse another plan's
        // speed test.
        #expect(first.prefix(2) == ["backup --json", "cat config"])
        #expect(first.filter { $0 == "cat config" }.count == 1)
        #expect(await f.history().repositoryID != nil)

        try Self.addFolders(f, "two")
        let afterFirst = subcommands().count
        let second = try await f.runner.runBackup(planID: f.planID, trigger: .scheduled)
        #expect(!subcommands().dropFirst(afterFirst).contains("cat config"), "the ID is kept, so it isn’t read again")
        #expect(!second.isFirstBackup)
        #expect(try #require(second.listingsStored) > 0)
    }

    @Test func aReplacedRepositoryGivesNoFigure() async throws {
        let f = try await RunnerFixture.make()
        defer { f.remove() }
        try Self.addFolders(f, "one")
        _ = try await f.runner.runBackup(planID: f.planID, trigger: .scheduled)
        let id = try #require(await f.history().repositoryID)

        // The ID of a repository that was at this address before: its cache folder (made non-empty here, as it would
        // be) gains nothing.
        let stale = String(repeating: "ab", count: 32)
        let staleData = CachePacks.dataFolder(cacheDirectory: f.cache, repositoryID: stale)
            .appendingPathComponent("00", isDirectory: true)
        try FileManager.default.createDirectory(at: staleData, withIntermediateDirectories: true)
        try "old".write(to: staleData.appendingPathComponent("00aa"), atomically: true, encoding: .utf8)
        _ = try await f.state.updateHistory(f.planID) { $0.repositoryID = stale }
        try Self.addFolders(f, "two")
        let replaced = try await f.runner.runBackup(planID: f.planID, trigger: .scheduled)
        guard case .success = replaced.outcome else {
            Issue.record("expected success, got \(replaced.outcome)")
            return
        }
        #expect(try #require(replaced.summary).treeBlobs > 0)
        #expect(replaced.listingsStored == nil, "nil, never a 0 that would look normal")
        #expect(replaced.listingsGrowth == nil)
        #expect(!(try Self.runLogLines(f, replaced).contains { $0.hasPrefix("Folder listings stored: ") }))
        #expect(await f.history().repositoryID == id, "forgotten, and read again after the backup")

        try Self.addFolders(f, "three")
        let next = try await f.runner.runBackup(planID: f.planID, trigger: .scheduled)
        #expect(try #require(next.listingsStored) > 0)
    }

    /// A repository created at the plan's address is a new repository with a new ID: the one kept is forgotten, so it
    /// is read after the next backup rather than naming a folder restic no longer writes (final review I2).
    @Test func creatingTheRepositoryForgetsAKeptID() async throws {
        let f = try await RunnerFixture.make(createRepository: false)
        defer { f.remove() }
        _ = try await f.state.updateHistory(f.planID) { $0.repositoryID = String(repeating: "ab", count: 32) }
        _ = try await f.runner.createRepository(planID: f.planID)
        #expect(await f.history().repositoryID == nil)
    }

    /// A stale ID whose cache folder doesn't exist: the folder is empty before the backup and still empty after one
    /// that stored folder listings, so restic writes elsewhere. No figure, and the ID is forgotten and read again, so
    /// the check doesn't go quiet for good (final review I2).
    @Test func aStaleIDWithNoCacheFolderIsForgotten() async throws {
        let f = try await RunnerFixture.make()
        defer { f.remove() }
        try Self.addFolders(f, "one")
        _ = try await f.runner.runBackup(planID: f.planID, trigger: .scheduled)
        let id = try #require(await f.history().repositoryID)

        let stale = String(repeating: "cd", count: 32)
        _ = try await f.state.updateHistory(f.planID) { $0.repositoryID = stale }
        try Self.addFolders(f, "two")
        let replaced = try await f.runner.runBackup(planID: f.planID, trigger: .scheduled)
        guard case .success = replaced.outcome else {
            Issue.record("expected success, got \(replaced.outcome)")
            return
        }
        #expect(try #require(replaced.summary).treeBlobs > 0)
        #expect(replaced.listingsStored == nil, "nil, never a 0 that would look normal")
        #expect(replaced.listingsGrowth == nil)
        #expect(await f.history().repositoryID == id, "forgotten, and read again after the backup")

        try Self.addFolders(f, "three")
        let next = try await f.runner.runBackup(planID: f.planID, trigger: .scheduled)
        #expect(try #require(next.listingsStored) > 0)
    }

    @Test func aClearedCacheGivesNoFigure() async throws {
        let f = try await RunnerFixture.make(listingsThresholds: .init(minimumBytes: 1, earlyBytes: 1, ratio: 1))
        defer { f.remove() }
        try Self.addFolders(f, "one")
        _ = try await f.runner.runBackup(planID: f.planID, trigger: .scheduled)
        try Self.addFolders(f, "two")
        let measured = try await f.runner.runBackup(planID: f.planID, trigger: .scheduled)
        #expect(measured.listingsStored != nil)
        let id = try #require(await f.history().repositoryID)

        // macOS purging ~/Library/Caches, or the person clearing it: restic fetches the parent's listings again.
        try FileManager.default.removeItem(at: try await Self.cacheFolder(f))
        try Self.addFolders(f, "three")
        let cleared = try await f.runner.runBackup(planID: f.planID, trigger: .scheduled)
        guard case .success = cleared.outcome else {
            Issue.record("expected success, got \(cleared.outcome)")
            return
        }
        #expect(cleared.listingsStored == nil)
        #expect(cleared.listingsGrowth == nil, "not flagged, even with every threshold at 1")
        #expect(await f.history().repositoryID == id, "the ID is kept")

        try Self.addFolders(f, "four")
        let next = try await f.runner.runBackup(planID: f.planID, trigger: .scheduled)
        #expect(try #require(next.listingsStored) > 0)
    }

    /// Settings' "Clear…" empties the whole cache, so the next backup downloads the parent snapshot's folder listings
    /// again: no figure and no alert, as for a cache macOS purged (`aClearedCacheGivesNoFigure`). With every threshold at
    /// 1 the same backup without the clear would be flagged (`aFlaggedBackupIsStillASuccess`).
    @Test func aBackupAfterAClearRaisesNoListingsAlert() async throws {
        let f = try await RunnerFixture.make(listingsThresholds: .init(minimumBytes: 1, earlyBytes: 1, ratio: 1))
        defer { f.remove() }
        try Self.addFolders(f, "one")
        _ = try await f.runner.runBackup(planID: f.planID, trigger: .scheduled)
        let id = try #require(await f.history().repositoryID)
        #expect(await f.history().activeAlerts.isEmpty)

        _ = try await f.state.clearResticCache()
        try Self.addFolders(f, "two")
        let afterClear = try await f.runner.runBackup(planID: f.planID, trigger: .scheduled)
        guard case .success = afterClear.outcome else {
            Issue.record("expected success, got \(afterClear.outcome)")
            return
        }
        #expect(afterClear.listingsStored == nil)
        #expect(afterClear.listingsGrowth == nil, "not flagged, even with every threshold at 1")
        #expect(await f.history().activeAlerts.isEmpty, "no folder-listings alert")
        #expect(await f.history().repositoryID == id, "the ID is kept")
    }

    @Test func noFigureForAFailedBackup() async throws {
        let f = try await RunnerFixture.make()
        defer { f.remove() }
        try Self.addFolders(f, "one")
        _ = try await f.runner.runBackup(planID: f.planID, trigger: .scheduled)
        let id = try #require(await f.history().repositoryID)

        try FileManager.default.removeItem(at: f.repository)
        try Self.addFolders(f, "two")
        let failed = try await f.runner.runBackup(planID: f.planID, trigger: .scheduled)
        #expect(failed.outcome == .repositoryMissing)
        #expect(failed.listingsStored == nil)
        #expect(failed.listingsGrowth == nil)
        #expect(await f.history().repositoryID == id)
    }

    @Test func aFailedFirstBackupReadsNoID() async throws {
        let f = try await RunnerFixture.make()
        defer { f.remove() }
        try FileManager.default.removeItem(at: f.repository)
        try Self.addFolders(f, "one")
        let failed = try await f.runner.runBackup(planID: f.planID, trigger: .scheduled)
        #expect(failed.outcome == .repositoryMissing)
        #expect(await f.history().repositoryID == nil)
        #expect(!f.agentLog.value.contains { $0.contains("repository ID") }, "no `cat config` after it to fail")
    }

    @Test func aFlaggedBackupIsStillASuccess() async throws {
        let f = try await RunnerFixture.make(listingsThresholds: .init(minimumBytes: 1, earlyBytes: 1, ratio: 1))
        defer { f.remove() }
        try Self.addFolders(f, "one")
        let first = try await f.runner.runBackup(planID: f.planID, trigger: .scheduled)
        #expect(first.listingsGrowth == nil)
        let forgetsBefore = await f.operations().filter { $0 == .forget(dryRun: false) }.count

        try Self.addFolders(f, "two")
        f.clock.advance(3600)
        let second = try await f.runner.runBackup(planID: f.planID, trigger: .scheduled)
        let bytes = try #require(second.listingsStored)
        #expect(second.listingsGrowth == ListingsGrowth(bytes: bytes, usual: nil))
        #expect(await Self.stored(f, second)?.listingsGrowth == second.listingsGrowth)
        guard case .success = second.outcome else {
            Issue.record("expected success, got \(second.outcome)")
            return
        }
        #expect(await f.history().lastSuccessAt == second.endedAt)
        #expect(await f.pings() == [.success, .success])
        let ops = await f.operations()
        #expect(ops.filter { $0 == .forget(dryRun: false) }.count == forgetsBefore + 1, "retention is unaffected")
        #expect(ops.last(where: { $0 == .backup || $0 == .forget(dryRun: false) }) == .forget(dryRun: false))
        #expect(f.agentLog.value.contains {
            $0.contains(f.planID.uuidString) && $0.contains("\(bytes) bytes") && $0.contains("folder listings")
        })
    }
}

/// The size of restic's whole cache folder for Diagnostics (final review I3): measured once at launch, and at the end
/// of each backup's turn of the queue, after its maintenance, where a prune is what shrinks the cache.
extension ListingsRunnerTests {
    static func cacheSize(_ f: RunnerFixture) throws -> Int64 {
        try #require(CachePacks.list(f.cache)).sizes.values.reduce(0, +)
    }

    @Test func theCacheIsMeasuredAfterAPruneEvenWithinTheHour() async throws {
        let f = try await RunnerFixture.make()
        defer { f.remove() }
        try Self.addFolders(f, "one")
        // Half an hour short of a week from the plan's creation, when its first prune is due.
        f.clock.advance(7 * 86_400 - 30 * 60)
        _ = try await f.runner.runBackup(planID: f.planID, trigger: .scheduled)
        await f.runner.cacheSizeMeasured()
        #expect(!(await f.operations()).contains(.prune))
        #expect(await f.state.status().resticCacheBytes == (try Self.cacheSize(f)))

        try Self.addFolders(f, "two")
        f.clock.advance(31 * 60)
        _ = try await f.runner.runBackup(planID: f.planID, trigger: .scheduled)
        #expect(await f.operations().contains(.prune))
        await f.runner.cacheSizeMeasured()
        #expect(
            await f.state.status().resticCacheBytes == (try Self.cacheSize(f)),
            "measured after the prune, though the last measurement was within the hour")
    }

    @Test func theAgentMeasuresTheCacheOnceAtLaunch() async throws {
        let f = try await RunnerFixture.make(createRepository: false)
        defer { f.remove() }
        await f.runner.cacheSizeMeasured()
        let atLaunch = try #require(await f.state.status().resticCacheBytes, "measured at launch, before any backup")

        try Data(count: 1000).write(to: f.cache.appendingPathComponent("later"))
        f.clock.advance(2 * 3600)
        await f.runner.recoverAfterStart()
        await f.runner.cacheSizeMeasured()
        #expect(await f.state.status().resticCacheBytes == atLaunch, "once: a second call only waits for the first")
    }
}

/// An unchanged backup makes no snapshot, so it has no figure and isn't flagged. In the serialised `Unchanged` suite,
/// whose fixtures live in /Users/Shared (see `PlanRunnerTests.Unchanged`): one created alongside its tests in parallel
/// would change their ancestors' metadata and give them a snapshot.
extension PlanRunnerTests.Unchanged {
    @Test(.runsRestic) func anUnchangedBackupHasNoListingsFigure() async throws {
        let f = try await RunnerFixture.make(
            stableAncestors: true, listingsThresholds: .init(minimumBytes: 1, earlyBytes: 1, ratio: 1))
        defer { f.remove() }
        try ListingsRunnerTests.addFolders(f, "one")
        _ = try await f.runner.runBackup(planID: f.planID, trigger: .scheduled)

        let second = try await f.runner.runBackup(planID: f.planID, trigger: .scheduled)
        #expect(second.outcome == .unchanged)
        #expect(second.listingsStored == nil)
        #expect(second.listingsGrowth == nil)
    }
}
