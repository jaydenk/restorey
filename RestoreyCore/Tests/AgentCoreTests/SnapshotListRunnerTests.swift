import Foundation
import Testing
import TestSupport
@testable import AgentCore
import RestoreyCore

/// `listSnapshots` against the vendored restic and a real temporary repository: the Restore Files list holds the
/// snapshots under the plan's host label, newest first, each classed by who made it; listing changes and records
/// nothing; and it is refused while the agent winds down.
@Suite(.runsRestic, .serialized)
struct SnapshotListRunnerTests {
    /// Adopted at noon on 1 Oct 2026, local time (restic's `--time` is local too).
    private static let adoptedAt = Calendar.current.date(
        from: DateComponents(year: 2026, month: 10, day: 1, hour: 12))!

    private func fixture() async throws -> RunnerFixture {
        try await RunnerFixture.make(origin: .adopted) { $0.adoptedAt = Self.adoptedAt }
    }

    /// One snapshot made with plain restic, outside the runner, at `hour` o'clock on 1 Oct 2026. Returns its ID.
    @discardableResult
    private func snapshot(
        _ f: RunnerFixture, host: String = "fixturehost", tags: [String] = [], paths: [URL]? = nil, hour: Int
    ) async throws -> String {
        let time = String(format: "2026-10-01 %02d:00:00", hour)
        let args = ["backup", "--json", "--cache-dir", f.cache.path, "--host=\(host)"]
            + tags.map { "--tag=\($0)" } + ["--time=\(time)", "--"] + (paths ?? [f.source]).map(\.path)
        let done = try await f.restic(.backup) { $0.arguments = args }
        #expect(done.exitCode == 0, "seed backup: \(done.stderrTail)")
        return try #require(done.summary?.snapshotID)
    }

    @Test func theListHoldsThisHostsSnapshotsNewestFirstEachClassed() async throws {
        let f = try await fixture()
        defer { f.remove() }
        try f.write("a.txt", "a")
        let extra = f.root.appendingPathComponent("extra")
        try FileManager.default.createDirectory(at: extra, withIntermediateDirectories: true)
        try "x".write(to: extra.appendingPathComponent("f.txt"), atomically: true, encoding: .utf8)

        let before = try await snapshot(f, paths: [f.source, extra], hour: 9)
        let own = try await snapshot(f, tags: ["restorey:\(f.planID.uuidString)"], hour: 13)
        let otherPlan = try await snapshot(f, tags: ["restorey:\(UUID().uuidString)"], hour: 14)
        let untaggedAfter = try await snapshot(f, hour: 15)
        let otherHost = try await snapshot(f, host: "other-mac", hour: 16)

        let reply = try await f.state.listSnapshots(f.planID)

        #expect(reply.entries.map(\.id) == [untaggedAfter, otherPlan, own, before])
        #expect(!reply.entries.contains { $0.id == otherHost })
        #expect(reply.entries.map(\.origin) == [.other, .other, .thisPlan, .beforeThisPlan])
        #expect(reply.entries.allSatisfy { SnapshotEntry.isValidID($0.id) })
        let noon = Self.adoptedAt
        #expect(reply.entries.map(\.time) == [3, 2, 1, -3].map { noon.addingTimeInterval($0 * 3600) })
        #expect(Set(try #require(reply.entries.last).paths) == Set([f.source.path, extra.path].map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }))
    }

    @Test func aRepositoryWithNoSnapshotsGivesAnEmptyList() async throws {
        let f = try await fixture()
        defer { f.remove() }
        #expect(try await f.state.listSnapshots(f.planID) == SnapshotListReply(entries: []))
    }

    /// Like the earlier-snapshots preview: no history record, no in-progress marker, no run log, no lock left.
    @Test func listingRecordsNothing() async throws {
        let f = try await fixture()
        defer { f.remove() }
        try f.write("a.txt", "a")
        try await snapshot(f, hour: 9)
        let recordsBefore = await f.history().recent
        let runs = f.logs.appendingPathComponent("runs/\(f.planID.uuidString)")
        let logsBefore = (try? FileManager.default.contentsOfDirectory(atPath: runs.path)) ?? []

        let reply = try await f.state.listSnapshots(f.planID)

        #expect(reply.entries.count == 1)
        #expect(await f.history().recent == recordsBefore)
        #expect(await f.history().runningRecordID == nil)
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: runs.path)) ?? []).sorted() == logsBefore.sorted())
        #expect(f.lockFiles().isEmpty)
    }

    /// The list doesn't wait its turn behind a backup or anything else in the repository's queue (owner, 8 Dec 2026):
    /// it takes no lock, so it reads beside whatever is running.
    @Test func theListArrivesWhileTheRepositorysQueueIsHeld() async throws {
        let f = try await fixture()
        defer { f.remove() }
        try f.write("a.txt", "a")
        try await snapshot(f, hour: 9)
        // The queue is held, as by a backup that is running.
        let gate = Gate()
        let entered = Gate()
        let key = RepositoryQueues.key(for: await f.plan().repository)
        let queues = f.dependencies.queues
        let held = Task {
            await queues.run(repository: key) {
                entered.open()
                await gate.wait()
            }
        }
        await entered.wait()
        defer { gate.open() }
        let reply = try await f.state.listSnapshots(f.planID)

        #expect(reply.entries.count == 1)
        #expect(f.lockFiles().isEmpty)
        gate.open()
        await held.value
    }

    /// Holds every restic the runner starts at its password, until `release`.
    private func holdRestic(_ f: RunnerFixture) throws -> URL {
        let go = f.root.appendingPathComponent("go")
        let password = f.root.appendingPathComponent("password").path
        try "#!/bin/sh\nwhile [ ! -f '\(go.path)' ]; do sleep 0.05; done\ncat '\(password)'\n"
            .write(to: f.helper, atomically: true, encoding: .utf8)
        return go
    }

    private func release(_ go: URL) { FileManager.default.createFile(atPath: go.path, contents: nil) }

    private func resticRunning(_ f: RunnerFixture) async -> Bool { !(await f.supervisor.all().isEmpty) }

    /// The list isn't a run of the plan and takes no lock: Pause Backups and Cancel Backup are about backups and leave
    /// it alone, and Cancel Backup with only the list being fetched has nothing to cancel (as for a contents read).
    @Test func pauseBackupsAndCancelBackupLeaveAListBeingFetched() async throws {
        let f = try await fixture()
        defer { f.remove() }
        try f.write("a.txt", "a")
        try await snapshot(f, hour: 9)
        let go = try holdRestic(f)
        defer { release(go) }
        let listing = Task { try await f.state.listSnapshots(f.planID) }
        #expect(await eventually { await resticRunning(f) })

        #expect(try await f.state.cancel(f.planID).outcome == .nothingToCancel)
        _ = try await f.state.pause(f.planID, for: .oneHour)
        release(go)

        #expect(try await listing.value.entries.count == 1)
    }

    /// Deleting the plan and the system stopping the agent still stop it.
    @Test func deletingThePlanAndTheSystemStopStillStopAListBeingFetched() async throws {
        let f = try await fixture()
        defer { f.remove() }
        try f.write("a.txt", "a")
        try await snapshot(f, hour: 9)
        let go = try holdRestic(f)
        defer { release(go) }

        let stopped = Task { try await f.state.listSnapshots(f.planID) }
        #expect(await eventually { await resticRunning(f) })
        await f.runner.interruptAll(.systemStop, killAfter: .seconds(5))
        await #expect(throws: AgentError.self) { try await stopped.value }

        let deleted = Task { try await f.state.listSnapshots(f.planID) }
        #expect(await eventually { await resticRunning(f) })
        #expect(try await f.state.deletePlan(f.planID).plans.isEmpty)
        await #expect(throws: AgentError.self) { try await deleted.value }
    }

    @Test func listingIsRefusedWhileDrainingAndForAnUnknownPlan() async throws {
        let f = try await fixture()
        defer { f.remove() }
        await #expect(throws: AgentError.unknownPlan) { try await f.state.listSnapshots(UUID()) }
        #expect(await f.state.prepareForRestart())
        await #expect(throws: AgentError.draining) { try await f.state.listSnapshots(f.planID) }
    }
}
