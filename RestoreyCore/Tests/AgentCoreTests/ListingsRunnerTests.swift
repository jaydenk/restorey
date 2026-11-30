import Foundation
import Testing
@testable import AgentCore
import RestoreyCore

/// The folder-listings check in the runner (spec 2026-11-30-folder-listings-check): each backup that made a snapshot
/// records the bytes of folder listings it stored, measured from what restic's cache for the repository gained, and
/// whether they were unusually large for the plan. Real restic runs against a local repository with a temporary cache.
@Suite(.timeLimit(.minutes(3)))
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

    @Test func aBackupRecordsTheListingsItStored() async throws {
        let f = try await RunnerFixture.make()
        defer { f.remove() }
        try Self.addFolders(f, "tree")

        let record = try await f.runner.runBackup(planID: f.planID, trigger: .scheduled)
        guard case .success = record.outcome else {
            Issue.record("expected success, got \(record.outcome)")
            return
        }
        let bytes = try #require(record.listingsStored)
        #expect(bytes > 0)
        #expect(record.isFirstBackup)
        #expect(record.listingsGrowth == nil)
        let kept = try #require(await Self.stored(f, record))
        #expect(kept.listingsStored == bytes)
        #expect(kept.isFirstBackup)
        #expect(await f.history().repositoryID == (try await Self.catConfigID(f)))
        let line = try #require(try Self.runLogLines(f, record).first { $0.hasPrefix("Folder listings stored: ") })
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
        func catConfigs() -> Int {
            ((try? String(contentsOf: calls, encoding: .utf8)) ?? "").split(separator: "\n").filter { $0 == "cat config" }.count
        }
        let f = try await RunnerFixture.make(executable: wrapper)
        defer { f.remove() }
        try Self.addFolders(f, "one")
        let setUp = catConfigs()

        let first = try await f.runner.runBackup(planID: f.planID, trigger: .scheduled)
        #expect(first.listingsStored != nil)
        #expect(catConfigs() == setUp + 1)
        #expect(await f.history().repositoryID != nil)

        try Self.addFolders(f, "two")
        let second = try await f.runner.runBackup(planID: f.planID, trigger: .scheduled)
        #expect(catConfigs() == setUp + 1, "the ID is kept, so it isn’t read again")
        #expect(!second.isFirstBackup)
        #expect(try #require(second.listingsStored) > 0)
    }

    @Test func aReplacedRepositoryGivesNoFigure() async throws {
        let f = try await RunnerFixture.make()
        defer { f.remove() }
        try Self.addFolders(f, "one")
        _ = try await f.runner.runBackup(planID: f.planID, trigger: .scheduled)
        let id = try #require(await f.history().repositoryID)

        // The ID of a repository that was at this address before: its cache folder gains nothing.
        _ = try await f.state.updateHistory(f.planID) { $0.repositoryID = String(repeating: "ab", count: 32) }
        try Self.addFolders(f, "two")
        let replaced = try await f.runner.runBackup(planID: f.planID, trigger: .scheduled)
        guard case .success = replaced.outcome else {
            Issue.record("expected success, got \(replaced.outcome)")
            return
        }
        #expect(try #require(replaced.summary).treeBlobs > 0)
        #expect(replaced.listingsStored == nil, "nil, never a 0 that would look normal")
        #expect(replaced.listingsGrowth == nil)
        #expect(await f.history().repositoryID == nil, "forgotten, so the next backup reads it again")
        #expect(!(try Self.runLogLines(f, replaced).contains { $0.hasPrefix("Folder listings stored: ") }))

        try Self.addFolders(f, "three")
        let next = try await f.runner.runBackup(planID: f.planID, trigger: .scheduled)
        #expect(try #require(next.listingsStored) > 0)
        #expect(await f.history().repositoryID == id)
    }

    @Test func noFigureForAFailedBackup() async throws {
        let f = try await RunnerFixture.make()
        defer { f.remove() }
        try Self.addFolders(f, "one")
        _ = try await f.runner.runBackup(planID: f.planID, trigger: .scheduled)
        #expect(await f.history().repositoryID != nil)

        try FileManager.default.removeItem(at: f.repository)
        try Self.addFolders(f, "two")
        let failed = try await f.runner.runBackup(planID: f.planID, trigger: .scheduled)
        #expect(failed.outcome == .repositoryMissing)
        #expect(failed.listingsStored == nil)
        #expect(failed.listingsGrowth == nil)
        #expect(!failed.isFirstBackup)
    }

    @Test func aFlaggedBackupIsStillASuccess() async throws {
        let f = try await RunnerFixture.make(listingsThresholds: .init(minimumBytes: 1, earlyBytes: 1, ratio: 1))
        defer { f.remove() }
        try Self.addFolders(f, "one")
        let first = try await f.runner.runBackup(planID: f.planID, trigger: .scheduled)
        #expect(first.listingsGrowth == nil, "the first backup is never flagged")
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

/// An unchanged backup makes no snapshot, so it has no figure and isn't flagged. In the serialised `Unchanged` suite,
/// whose fixtures live in /Users/Shared (see `PlanRunnerTests.Unchanged`): one created alongside its tests in parallel
/// would change their ancestors' metadata and give them a snapshot.
extension PlanRunnerTests.Unchanged {
    @Test func anUnchangedBackupHasNoListingsFigure() async throws {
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
