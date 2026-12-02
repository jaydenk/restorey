import Foundation
import Testing
import TestSupport
@testable import AgentCore
@testable import RestoreyCore

/// Clearing restic's cache from Settings ▸ General (release design, "Clear restic's cache"): the agent empties the
/// fixture's temporary cache folder only when no restic is running or waiting anywhere, holding every repository's
/// queue while it does, then measures the cache again. Real restic against a local repository.
@Suite(.runsRestic)
struct CacheClearRunnerTests {
    static func error(_ work: () async throws -> Void) async -> AgentError? {
        do {
            try await work()
            return nil
        } catch {
            return error as? AgentError
        }
    }

    static func contents(_ folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path)
    }

    /// A file in the cache that a refused clear must leave.
    static func marker(_ f: RunnerFixture) throws -> URL {
        let url = f.cache.appendingPathComponent("marker")
        try Data(count: 10).write(to: url)
        return url
    }

    @Test func itClearsAndReportsTheNewSize() async throws {
        let f = try await RunnerFixture.make()
        defer { f.remove() }
        try f.write("a.txt", "one")
        _ = try await f.runner.runBackup(planID: f.planID, trigger: .scheduled)
        let before = try #require(CachePacks.list(f.cache)).sizes.values.reduce(0, +)
        #expect(before > 0, "the backup filled the cache")

        let status = try await f.state.clearResticCache()

        #expect(try Self.contents(f.cache).isEmpty)
        #expect(status.resticCacheBytes == 0)
        #expect(await f.state.status().resticCacheBytes == 0)
        #expect(f.agentInfo.value.contains(
            "Cleared restic’s cache: freed \(DisplayFormat.size(before, locale: Locale(identifier: "en_AU")))"))

        // The next backup fills it again and succeeds.
        try f.write("b.txt", "two")
        guard case .success = try await f.runner.runBackup(planID: f.planID, trigger: .scheduled).outcome else {
            Issue.record("expected the backup after a clear to succeed")
            return
        }
    }

    @Test func aRunningBackupRefusesIt() async throws {
        let held = try AgentReplacementTests.HeldBackup()
        defer { held.remove() }
        let f = try await RunnerFixture.make(executable: held.wrapper)
        defer { f.remove() }
        try f.write("a.txt", "one")
        let marker = try Self.marker(f)

        let run = Task { try await f.runner.runBackup(planID: f.planID, trigger: .scheduled) }
        try await held.waitUntilStarted()
        #expect(await Self.error { _ = try await f.state.clearResticCache() } == .cacheBusy)
        #expect(AgentError.cacheBusy.message == "A backup is running. Try again when it has finished.")
        #expect(FileManager.default.fileExists(atPath: marker.path), "the cache untouched")

        try held.release()
        guard case .success = try await run.value.outcome else {
            Issue.record("expected the held backup to succeed")
            return
        }
        _ = try await f.state.clearResticCache()
        #expect(try Self.contents(f.cache).isEmpty, "allowed once the backup's turn has ended")
    }

    /// Review Focus 2. Every restic the runner starts runs inside a turn of its repository's queue (a credentials check
    /// included), and `SupervisedProcesses` holds each one from spawn to exit; the clear refuses on either. A live
    /// supervised process with nothing queued stands for restic outside the queues, which nothing starts today.
    @Test func resticOutsideTheQueuesRefusesIt() async throws {
        let f = try await RunnerFixture.make()
        defer { f.remove() }
        let marker = try Self.marker(f)
        let me = try #require(processInfo(pid: getpid()))
        await f.supervisor.insert(pid: getpid(), planID: f.planID, startTime: me.startTime)

        #expect(await Self.error { _ = try await f.state.clearResticCache() } == .cacheBusy)
        #expect(FileManager.default.fileExists(atPath: marker.path))

        await f.supervisor.remove(pid: getpid(), startTime: me.startTime)
        _ = try await f.state.clearResticCache()
        #expect(!FileManager.default.fileExists(atPath: marker.path))
    }

    /// Settings' check of typed credentials runs `restic cat config` in its repository's turn: held mid-run, it refuses
    /// the clear.
    @Test func aCredentialsCheckInFlightRefusesIt() async throws {
        let restic = try ResticBinary.require()
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("restorey-held-check-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let hold = dir.appendingPathComponent("hold"), started = dir.appendingPathComponent("started")
        let wrapper = dir.appendingPathComponent("restic.sh")
        try """
            #!/bin/sh
            if [ -f '\(hold.path)' ]; then
              : > '\(started.path)'
              while [ -f '\(hold.path)' ]; do /bin/sleep 0.05; done
            fi
            exec '\(restic.path)' "$@"

            """.write(to: wrapper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wrapper.path)
        let f = try await RunnerFixture.make(executable: wrapper)
        defer { f.remove() }
        let marker = try Self.marker(f)

        try Data().write(to: hold)
        let id = f.planID
        let check = Task {
            try await f.state.probeRepository(
                id, candidates: [SecretEntry(key: .repositoryPassword(id), value: RunnerFixture.password)])
        }
        try await AgentReplacementTests.until { FileManager.default.fileExists(atPath: started.path) }
        #expect(await Self.error { _ = try await f.state.clearResticCache() } == .cacheBusy)
        #expect(FileManager.default.fileExists(atPath: marker.path))

        try FileManager.default.removeItem(at: hold)
        _ = try await check.value
        _ = try await f.state.clearResticCache()
        #expect(!FileManager.default.fileExists(atPath: marker.path))
    }

    /// An upload speed test runs `networkQuality`, not restic, and never reads restic's cache, so one in flight doesn't
    /// refuse the clear.
    @Test func aSpeedTestInFlightDoesNotRefuseIt() async throws {
        let f = try await RunnerFixture.make(createRepository: false)
        defer { f.remove() }
        let marker = try Self.marker(f)
        let gate = Gate()
        f.speedTest.hold.set(gate)
        let test = Task { await f.runner.runSpeedTest(.wiFi(name: "Home")) }
        #expect(await eventually { f.speedTest.calls.value == 1 })

        _ = try await f.state.clearResticCache()
        #expect(!FileManager.default.fileExists(atPath: marker.path))
        gate.open()
        _ = await test.value
    }

    /// A backup that starts while the cache is being cleared waits for the clear's hold on the queues to end. The hold
    /// is taken here through the runner's own queues with work that waits, standing in for the clear, which is too
    /// quick to catch mid-way.
    @Test func aBackupStartedDuringAClearWaits() async throws {
        let held = try AgentReplacementTests.HeldBackup()
        defer { held.remove() }
        try held.release()  // calls are logged, none is held
        let f = try await RunnerFixture.make(executable: held.wrapper)
        defer { f.remove() }
        try f.write("a.txt", "one")
        let started = Gate(), release = Gate()
        let queues = f.dependencies.queues
        let clear = Task {
            await queues.runExclusively {
                started.open()
                await release.wait()
            }
        }
        await started.wait()
        let callsBefore = held.calls

        let run = Task { try await f.runner.runBackup(planID: f.planID, trigger: .scheduled) }
        // The backup's turn is queued behind the hold.
        #expect(await eventually { await queues.pendingKeyCount == 1 })
        #expect(held.calls == callsBefore, "no restic call at all while the hold lasts")

        release.open()
        #expect(await clear.value != nil)
        guard case .success = try await run.value.outcome else {
            Issue.record("expected the backup to run once the hold ended")
            return
        }
        #expect(held.calls.dropFirst(callsBefore.count).first?.hasPrefix("backup") == true)
    }

    /// A turn queued or running with no restic in it (nothing supervised) is enough to refuse.
    @Test func aQueuedTurnWithNoProcessRefusesIt() async throws {
        let f = try await RunnerFixture.make(createRepository: false)
        defer { f.remove() }
        let marker = try Self.marker(f)
        let started = Gate(), release = Gate()
        let turn = await f.dependencies.queues.enqueue(repository: "elsewhere") {
            started.open()
            await release.wait()
        }
        await started.wait()
        #expect(await f.supervisor.all().isEmpty)

        #expect(await Self.error { _ = try await f.state.clearResticCache() } == .cacheBusy)
        #expect(FileManager.default.fileExists(atPath: marker.path))
        release.open()
        await turn.value()
        _ = try await f.state.clearResticCache()
        #expect(!FileManager.default.fileExists(atPath: marker.path))
    }

    /// An entry that can't be removed: the rest goes, the size is measured again, the agent log says what was freed and
    /// how many items stayed, and the caller gets the failure naming them.
    @Test func aPartialClearLogsWhatWasFreed() async throws {
        let f = try await RunnerFixture.make(createRepository: false)
        defer { f.remove() }
        _ = try Self.marker(f)
        let sealed = f.cache.appendingPathComponent("sealed", isDirectory: true)
        try FileManager.default.createDirectory(at: sealed, withIntermediateDirectories: true)
        try Data(count: 40).write(to: sealed.appendingPathComponent("inside"))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: sealed.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sealed.path) }

        let error = await Self.error { _ = try await f.state.clearResticCache() }
        guard case .operationFailed(let sentence)? = error else {
            Issue.record("expected the partial failure, got \(String(describing: error))")
            return
        }
        #expect(sentence.contains("sealed"))
        #expect(try Self.contents(f.cache) == ["sealed"])
        let freed = DisplayFormat.size(10, locale: Locale(identifier: "en_AU"))
        #expect(f.agentLog.value.contains("Cleared part of restic’s cache: freed \(freed); 1 item couldn’t be removed"))
        #expect(await f.state.status().resticCacheBytes != nil, "measured again")
    }

    @Test func aConfigErrorOrADrainRefusesIt() async throws {
        let f = try await RunnerFixture.make(createRepository: false)
        defer { f.remove() }
        let marker = try Self.marker(f)

        // A newer Restorey wrote config.json.
        let config = f.support.appendingPathComponent("config.json")
        let saved = try Data(contentsOf: config)
        try Data(#"{"schemaVersion": 99, "payload": {"plans": [], "somethingNew": true}}"#.utf8).write(to: config)
        let (broken, _) = await f.reloaded()
        #expect(await Self.error { _ = try await broken.clearResticCache() } == .configUnavailable)
        try saved.write(to: config)

        #expect(await f.state.prepareForRestart())
        #expect(await Self.error { _ = try await f.state.clearResticCache() } == .draining)
        #expect(FileManager.default.fileExists(atPath: marker.path))
    }
}
