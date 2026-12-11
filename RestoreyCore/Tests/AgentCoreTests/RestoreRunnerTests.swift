import Foundation
import Testing
import TestSupport
@testable import AgentCore
import RestoreyCore

/// A restore from the app (design of 8 Dec 2026) against the vendored restic and a real temporary repository: what
/// arrives in the new folder in Downloads, how each ending is read and what it leaves, and how a restore sits beside
/// the plan's backups, a delete, a drain and a crash.
@Suite(.runsRestic, .serialized)
struct RestoreRunnerTests {
    private static let snapshotTime = Date(timeIntervalSince1970: 1_796_599_260)

    private func fixture() async throws -> RunnerFixture {
        let f = try await RunnerFixture.make(origin: .created)
        let d = f.source.appendingPathComponent("d/sub")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        // Big enough that its data sits in a pack file of its own, apart from the folder listings' pack.
        var bytes = [UInt8](repeating: 0, count: 300_000)
        for index in bytes.indices { bytes[index] = UInt8.random(in: 0...255) }
        try Data(bytes).write(to: f.source.appendingPathComponent("d/one"))
        try f.write("d/sub/two", "two")
        try f.write("d/we[i]rd *?.txt", "odd")
        try f.write("top.txt", "top")
        return f
    }

    /// The source as the snapshot names it (`/var` leads to `/private/var`).
    private func source(_ f: RunnerFixture) -> String {
        URL(fileURLWithPath: f.source.path).resolvingSymlinksInPath().path
    }

    private func downloads(_ f: RunnerFixture) -> URL { f.home.appendingPathComponent("Downloads") }

    private func backUp(_ f: RunnerFixture) async throws -> String {
        let record = try await f.runner.runBackup(planID: f.planID, trigger: .manual)
        guard case .success(let id?) = record.outcome else {
            throw FixtureProblem("the seed backup ended \(record.outcome)")
        }
        return id
    }

    private struct FixtureProblem: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    private func request(_ f: RunnerFixture, _ id: String, _ path: String?) throws -> RestoreRequest {
        RestoreRequest(
            planID: f.planID, selection: try #require(RestoreSelection(snapshotID: id, path: path)),
            snapshotTime: Self.snapshotTime)
    }

    /// Starts a restore and waits for its report.
    private func restore(_ f: RunnerFixture, _ id: String, _ path: String?) async throws -> RestoreReport {
        _ = try await f.state.startRestore(try request(f, id, path))
        return try #require(await f.runner.waitForRestore(planID: f.planID))
    }

    private func subpaths(_ url: URL) -> [String] {
        ((try? FileManager.default.subpathsOfDirectory(atPath: url.path)) ?? []).sorted()
    }

    private func folders(_ f: RunnerFixture) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: downloads(f).path)) ?? []).sorted()
    }

    private func expectedName(_ f: RunnerFixture, item: String?) async -> String {
        let selection = RestoreSelection(snapshotID: String(repeating: "a", count: 64), path: item.map { "/x/\($0)" })!
        return RestoreDestination.name(
            for: selection.items, planName: await f.plan().name, snapshotTime: Self.snapshotTime, calendar: .current,
            locale: .current)
    }

    /// Holds the repository's queue, as a backup or any other restic step does, until the gate opens.
    private func holdQueue(_ f: RunnerFixture) async -> (gate: Gate, held: Task<Void, Never>) {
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
        return (gate, held)
    }

    /// Removes every pack file over 100 kB. Synchronous: a directory enumerator can't be iterated in an async context.
    private static func removeLargePacks(in data: URL) throws -> Int {
        let fm = FileManager.default
        var removed = 0
        for path in try fm.subpathsOfDirectory(atPath: data.path) {
            let url = data.appendingPathComponent(path)
            guard let size = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]).fileSize, size > 100_000
            else { continue }
            try fm.removeItem(at: url)
            removed += 1
        }
        return removed
    }

    private func resticIsRunning(_ f: RunnerFixture) async -> Bool {
        guard await f.status().restore?.waiting == false else { return false }
        return !(await f.supervisor.all().isEmpty)
    }

    // MARK: What arrives

    @Test func oneFolderArrivesDirectlyInANewFolderInDownloads() async throws {
        let f = try await fixture()
        defer { f.remove() }
        let id = try await backUp(f)
        let recordsBefore = await f.history().recent.count

        let report = try await restore(f, id, source(f) + "/d")

        guard case .restored(let items, _) = report.ending else {
            Issue.record("ended \(report.ending)")
            return
        }
        #expect(items == 5)
        let name = await expectedName(f, item: "d")
        #expect(report.destination == downloads(f).appendingPathComponent(name).path)
        #expect(folders(f) == [name])
        let folder = downloads(f).appendingPathComponent(name)
        #expect(subpaths(folder) == ["d", "d/one", "d/sub", "d/sub/two", "d/we[i]rd *?.txt"])
        #expect(FileManager.default.contentsEqual(
            atPath: folder.appendingPathComponent("d/one").path, andPath: f.source.appendingPathComponent("d/one").path))

        let history = await f.history()
        #expect(history.lastRestore == report)
        #expect(history.runningRestore == nil)
        #expect(history.runningRecordID == nil)
        #expect(history.recent.count == recordsBefore + 1)
        let record = try #require(history.recent.first)
        #expect(record.operation == .restore(report.items))
        #expect(record.outcome == .success(snapshotID: nil))
        #expect(!record.logFile.isEmpty)
        #expect(history.stoppedReason == nil)
        #expect(history.activeAlerts.isEmpty)
        let status = await f.status()
        #expect(status.restore == nil)
        #expect(status.lastRestore == report)
        // The newest record the menu and an older app read is never a restore's.
        #expect(status.lastRecord?.operation != record.operation)
        #expect(f.lockFiles().isEmpty)
    }

    @Test func everythingArrivesAtItsFullPath() async throws {
        let f = try await fixture()
        defer { f.remove() }
        let id = try await backUp(f)

        let report = try await restore(f, id, nil)

        guard case .restored = report.ending else {
            Issue.record("ended \(report.ending)")
            return
        }
        let folder = URL(fileURLWithPath: try #require(report.destination))
        #expect(folder.lastPathComponent == (await expectedName(f, item: nil)))
        let restored = folder.appendingPathComponent(String(source(f).dropFirst()))
        #expect(subpaths(restored) == ["d", "d/one", "d/sub", "d/sub/two", "d/we[i]rd *?.txt", "top.txt"])
    }

    @Test func aNameWithPatternCharactersRestoresThatFileAlone() async throws {
        let f = try await fixture()
        defer { f.remove() }
        try f.write("d/weird.txt", "plain")
        try f.write("d/i", "i")
        let id = try await backUp(f)

        let report = try await restore(f, id, source(f) + "/d/we[i]rd *?.txt")

        #expect(report.ending == .restored(items: 1, bytes: 3))
        #expect(subpaths(URL(fileURLWithPath: try #require(report.destination))) == ["we[i]rd *?.txt"])
    }

    @Test func aSecondRestoreOfTheSameThingGetsItsOwnFolder() async throws {
        let f = try await fixture()
        defer { f.remove() }
        let id = try await backUp(f)
        _ = try await restore(f, id, source(f) + "/d/sub")
        let second = try await restore(f, id, source(f) + "/d/sub")
        let name = await expectedName(f, item: "sub")
        #expect(folders(f) == [name, name + " 2"])
        #expect(second.destination == downloads(f).appendingPathComponent(name + " 2").path)
    }

    // MARK: Endings

    @Test func aPathTheBackupDoesNotHoldEndsNothingThereAndLeavesNoFolder() async throws {
        let f = try await fixture()
        defer { f.remove() }
        let id = try await backUp(f)
        // Its last part missing; an earlier part missing; a file where a folder is needed.
        for path in ["/d/nope", "/nope/x", "/top.txt/x"] {
            let report = try await restore(f, id, source(f) + path)
            #expect(report.ending == .nothingThere, "\(path): \(report.ending)")
            #expect(report.destination == nil)
            #expect(folders(f).isEmpty, "\(path)")
            // History says so too, instead of "Restored".
            guard case .failed(_, "Nothing at that path in this backup")? = await f.history().recent.first?.outcome else {
                Issue.record("\(path): recorded \(String(describing: await f.history().recent.first?.outcome))")
                continue
            }
        }
        #expect(await f.history().stoppedReason == nil)
    }

    @Test func itemsThatCannotBeRestoredAreListedAndTheFolderIsMarked() async throws {
        let f = try await fixture()
        defer { f.remove() }
        let id = try await backUp(f)
        // The pack holding `d/one`'s data goes; the folder listings (a smaller pack) stay.
        let data = f.repository.appendingPathComponent("data")
        let removed = try Self.removeLargePacks(in: data)
        try #require(removed == 1)

        let report = try await restore(f, id, source(f) + "/d")

        guard case .withFailures(_, let failed, let more) = report.ending else {
            Issue.record("ended \(report.ending)")
            return
        }
        #expect(more == 0)
        #expect(failed.contains { $0.path == source(f) + "/d/one" })
        #expect(Set(failed.map(\.path)).count == failed.count)
        #expect(failed.allSatisfy { $0.path.hasPrefix(source(f) + "/d") })
        let name = await expectedName(f, item: "d")
        #expect(folders(f) == [name + " (incomplete)"])
        #expect(report.destination == downloads(f).appendingPathComponent(name + " (incomplete)").path)
        // Not a failed backup: no alert, no ping, and the plan carries on.
        let history = await f.history()
        #expect(history.activeAlerts.isEmpty && history.stoppedReason == nil)
        #expect(await f.status().alerts.isEmpty)
        #expect(await f.pings().allSatisfy { if case .fail = $0 { false } else { true } })
    }

    /// restic reported an item it couldn't restore and then stopped with a fatal error: the restore failed, not "some
    /// items couldn't be restored". What arrived is kept in a folder marked incomplete, and the item is still listed.
    @Test func aFatalErrorAfterAFailedItemFailsTheRestoreAndStillListsTheItem() async throws {
        let restic = try ResticBinary.require()
        let stub = FileManager.default.temporaryDirectory.appendingPathComponent("restorey-fatal-\(UUID().uuidString).sh")
        try """
            #!/bin/sh
            [ "$1" = restore ] || exec '\(restic.path)' "$@"
            '\(restic.path)' "$@"
            echo '{"message_type":"error","error":{"message":"ReadFull: unexpected EOF"},"during":"restore","item":"/d/one"}' >&2
            echo '{"message_type":"exit_error","code":1,"message":"Fatal: load <index/0123abcd>: ciphertext verification failed"}' >&2
            exit 1

            """.write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
        defer { try? FileManager.default.removeItem(at: stub) }
        let f = try await RunnerFixture.make(origin: .created, executable: stub)
        defer { f.remove() }
        try FileManager.default.createDirectory(at: f.source.appendingPathComponent("d"), withIntermediateDirectories: true)
        try f.write("d/one", "one")
        try f.write("d/two", "two")
        let id = try await backUp(f)

        let report = try await restore(f, id, source(f) + "/d")

        guard case .failed(let sentence, let items?) = report.ending else {
            Issue.record("ended \(report.ending)")
            return
        }
        #expect(sentence.contains("ciphertext verification failed"))
        #expect(items == RestoreFailedItems(
            items: [RestoreFailedItem(path: source(f) + "/d/one", message: "ReadFull: unexpected EOF")], more: 0))
        let name = await expectedName(f, item: "d")
        #expect(folders(f) == [name + " (incomplete)"])
        #expect(report.destination == downloads(f).appendingPathComponent(name + " (incomplete)").path)
        #expect(await f.history().lastRestore?.ending == report.ending)
        #expect(await f.history().stoppedReason == nil)
    }

    @Test func aWrongPasswordFailsTheRestoreAndDoesNotStopThePlan() async throws {
        let f = try await fixture()
        defer { f.remove() }
        let id = try await backUp(f)
        try "not-the-password".write(to: f.root.appendingPathComponent("password"), atomically: true, encoding: .utf8)

        let report = try await restore(f, id, source(f) + "/d")

        guard case .failed(let sentence, nil) = report.ending else {
            Issue.record("ended \(report.ending)")
            return
        }
        #expect(sentence.localizedCaseInsensitiveContains("password"))
        #expect(report.destination == nil && folders(f).isEmpty)
        let history = await f.history()
        #expect(history.stoppedReason == nil)
        if case .stopped = await f.status().phase { Issue.record("the restore stopped the plan") }
        #expect(await f.status().alerts.isEmpty)
    }

    @Test func aStoppedPlanCanStillRestore() async throws {
        let f = try await fixture()
        defer { f.remove() }
        let id = try await backUp(f)
        try await f.state.updateHistory(f.planID) { $0.stoppedReason = "The repository password is wrong" }

        let report = try await restore(f, id, source(f) + "/d/sub")

        #expect(report.ending == .restored(items: 2, bytes: 3))
        #expect(await f.history().stoppedReason == "The repository password is wrong")
    }

    // MARK: Beside the plan's backups

    @Test func aRestoreWaitsItsTurnAndBackupControlsLeaveItAlone() async throws {
        let f = try await fixture()
        defer { f.remove() }
        let id = try await backUp(f)
        let (gate, held) = await holdQueue(f)

        let started = try await f.state.startRestore(try request(f, id, source(f) + "/d/sub"))
        let state = try #require(started.plans.first?.restore)
        #expect(state.waiting && state.progress == nil)
        if case .running = started.plans.first?.phase { Issue.record("a waiting restore shows the plan backing up") }

        // Cancel Backup and Pause Backups are about backups.
        _ = try await f.state.cancel(f.planID)
        _ = try await f.state.pause(f.planID, for: .oneHour)
        #expect(await f.status().restore?.waiting == true)
        // A second restore of the plan is refused while the first is waiting.
        await #expect(throws: AgentError.self) { _ = try await f.state.startRestore(try request(f, id, nil)) }

        gate.open()
        await held.value
        let report = try #require(await f.runner.waitForRestore(planID: f.planID))
        #expect(report.ending == .restored(items: 2, bytes: 3))
    }

    @Test func cancellingAWaitingRestoreMakesNoFolder() async throws {
        let f = try await fixture()
        defer { f.remove() }
        let id = try await backUp(f)
        let (gate, held) = await holdQueue(f)
        _ = try await f.state.startRestore(try request(f, id, source(f) + "/d/sub"))

        // It ends at once, not when its turn would have come: the window stops saying "Waiting", and another restore
        // can be asked for straight away.
        let cancelled = try await f.state.cancelRestore(f.planID)
        #expect(cancelled.plans.first?.restore == nil)
        #expect(cancelled.plans.first?.lastRestore?.ending == .cancelled)
        _ = try await f.state.startRestore(try request(f, id, source(f) + "/d/sub"))
        #expect(await f.status().restore?.waiting == true)

        gate.open()
        await held.value

        // The cancelled one's turn comes and goes without touching the second.
        let report = try #require(await f.runner.waitForRestore(planID: f.planID))
        #expect(report.ending == .restored(items: 2, bytes: 3))
        #expect(folders(f).count == 1)
        #expect(await f.status().restore == nil)
        #expect(await f.history().lastRestore == report)
        #expect(await f.history().recent.filter { $0.operation.isRestore }.count == 1)
    }

    @Test func deletingThePlanDoesNotWaitForARestoreStillWaitingItsTurn() async throws {
        let f = try await fixture()
        defer { f.remove() }
        let id = try await backUp(f)
        let (gate, held) = await holdQueue(f)
        defer { gate.open() }
        _ = try await f.state.startRestore(try request(f, id, source(f) + "/d/sub"))

        // The queue is still held: the delete must not wait for it.
        let status = try await f.state.deletePlan(f.planID)
        #expect(status.plans.isEmpty)

        gate.open()
        await held.value
        _ = await f.runner.waitForRestore(planID: f.planID)
        #expect(folders(f).isEmpty)
    }

    @Test func cancellingAWaitingRestoreRecordsNothing() async throws {
        let f = try await fixture()
        defer { f.remove() }
        let id = try await backUp(f)
        let (gate, held) = await holdQueue(f)
        _ = try await f.state.startRestore(try request(f, id, source(f) + "/d/sub"))
        _ = try await f.state.cancelRestore(f.planID)
        gate.open()
        await held.value
        let report = try #require(await f.runner.waitForRestore(planID: f.planID))
        #expect(report.ending == .cancelled)
        #expect(report.destination == nil && folders(f).isEmpty)
        #expect(await f.status().restore == nil)
        // Nothing ran, so nothing is in History.
        #expect(!(await f.history().recent.contains { if case .restore = $0.operation { true } else { false } }))
    }

    @Test func cancellingARunningRestoreStopsRestic() async throws {
        let f = try await fixture()
        defer { f.remove() }
        let id = try await backUp(f)
        // The helper holds restic at the password until `go` exists, so restic is running when Cancel arrives.
        let go = f.root.appendingPathComponent("go")
        let password = f.root.appendingPathComponent("password").path
        try "#!/bin/sh\nwhile [ ! -f '\(go.path)' ]; do sleep 0.05; done\ncat '\(password)'\n"
            .write(to: f.helper, atomically: true, encoding: .utf8)
        defer { FileManager.default.createFile(atPath: go.path, contents: nil) }

        _ = try await f.state.startRestore(try request(f, id, source(f) + "/d"))
        #expect(await eventually { await resticIsRunning(f) })

        _ = try await f.state.cancelRestore(f.planID)
        FileManager.default.createFile(atPath: go.path, contents: nil)

        let report = try #require(await f.runner.waitForRestore(planID: f.planID))
        #expect(report.ending == .cancelled)
        // Nothing had arrived, so no folder is left behind to explain.
        #expect(report.destination == nil && folders(f).isEmpty)
        let record = try #require(await f.history().recent.first)
        #expect(record.outcome == .cancelled)
        #expect(await f.history().runningRecordID == nil)
        let again = try await f.runner.backUpNow(f.planID)
        #expect(!again.alreadyRunning)
        _ = await f.runner.waitForBackgroundRun(planID: f.planID)
    }

    @Test func aBackupCanBeAskedForWhileARestoreWaits() async throws {
        let f = try await fixture()
        defer { f.remove() }
        let id = try await backUp(f)
        let (gate, held) = await holdQueue(f)
        _ = try await f.state.startRestore(try request(f, id, source(f) + "/d/sub"))

        try f.write("new.txt", "new")
        let reply = try await f.runner.backUpNow(f.planID)
        #expect(!reply.alreadyRunning)

        gate.open()
        await held.value
        let report = try #require(await f.runner.waitForRestore(planID: f.planID))
        #expect(report.ending == .restored(items: 2, bytes: 3))
        let backup = try #require(await f.runner.waitForBackgroundRun(planID: f.planID))
        guard case .success = backup.outcome else {
            Issue.record("the backup ended \(backup.outcome)")
            return
        }
    }

    // MARK: Refusals, drains, deletes and crashes

    @Test func aRestoreIsRefusedWhileDrainingAndForAnUnknownPlan() async throws {
        let f = try await fixture()
        defer { f.remove() }
        let id = try await backUp(f)
        var unknown = try request(f, id, nil)
        unknown.planID = UUID()
        await #expect(throws: AgentError.unknownPlan) { _ = try await f.state.startRestore(unknown) }
        #expect(await f.state.prepareForRestart())
        await #expect(throws: AgentError.draining) { _ = try await f.state.startRestore(try request(f, id, nil)) }
    }

    @Test func aDrainWaitsForARestore() async throws {
        let f = try await fixture()
        defer { f.remove() }
        let id = try await backUp(f)
        let (gate, held) = await holdQueue(f)
        _ = try await f.state.startRestore(try request(f, id, source(f) + "/d/sub"))

        let drained = Locked(false)
        let drain = Task {
            _ = await f.state.prepareForRestart()
            drained.set(true)
        }
        try await Task.sleep(for: .milliseconds(200))
        #expect(!drained.value)

        gate.open()
        await held.value
        await drain.value
        // It reached its turn after the drain began, so it never started restic.
        let report = try #require(await f.runner.waitForRestore(planID: f.planID))
        guard case .failed = report.ending else {
            Issue.record("ended \(report.ending)")
            return
        }
        #expect(folders(f).isEmpty)
    }

    @Test func deletingThePlanStopsItsRestore() async throws {
        let f = try await fixture()
        defer { f.remove() }
        let id = try await backUp(f)
        let go = f.root.appendingPathComponent("go")
        let password = f.root.appendingPathComponent("password").path
        try "#!/bin/sh\nwhile [ ! -f '\(go.path)' ]; do sleep 0.05; done\ncat '\(password)'\n"
            .write(to: f.helper, atomically: true, encoding: .utf8)
        defer { FileManager.default.createFile(atPath: go.path, contents: nil) }
        _ = try await f.state.startRestore(try request(f, id, source(f) + "/d"))
        #expect(await eventually { await resticIsRunning(f) })

        let deletion = Task { try await f.state.deletePlan(f.planID) }
        #expect(await eventually { await f.supervisor.all().isEmpty })
        FileManager.default.createFile(atPath: go.path, contents: nil)
        let status = try await deletion.value

        #expect(status.plans.isEmpty)
        let report = try #require(await f.runner.waitForRestore(planID: f.planID))
        #expect(report.ending == .cancelled)
        #expect(folders(f).isEmpty)
    }

    @Test func anAgentThatDiedMidRestoreMarksTheFolderWhenItNextStarts() async throws {
        let f = try await fixture()
        defer { f.remove() }
        let id = try await backUp(f)
        let selection = try request(f, id, source(f) + "/d").selection
        let folder = downloads(f).appendingPathComponent("Restored d")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "half".write(to: folder.appendingPathComponent("one"), atomically: true, encoding: .utf8)
        let record = RunRecord(
            id: UUID(), planID: f.planID, operation: .restore(selection.items), trigger: .manual, startedAt: f.clock.now,
            endedAt: f.clock.now, outcome: .interrupted, summary: nil, logFile: "")
        try await f.state.updateHistory(f.planID) {
            $0.runningRecord = record
            $0.runningRecordID = record.id
            $0.runningRestore = RunningRestore(destination: folder.path, snapshotTime: Self.snapshotTime)
        }
        let pingsBefore = await f.pings().count

        let (state, runner) = await f.reloaded()
        await runner.recoverAfterStart()

        let history = try await state.runInputs(f.planID).history
        #expect(history.runningRecordID == nil && history.runningRestore == nil)
        // Recovery's unlock of the repository is recorded after it.
        let restored = try #require(history.recent.first { $0.operation == .restore(selection.items) })
        #expect(restored.id == record.id)
        #expect(restored.outcome == .interrupted)
        #expect(history.lastRestore?.ending == .interrupted)
        #expect(history.lastRestore?.destination == folder.path + " (incomplete)")
        #expect(history.lastRestore?.snapshotTime == Self.snapshotTime)
        #expect(history.lastRestore?.items == selection.items)
        #expect(folders(f) == ["Restored d (incomplete)"])
        // An interrupted restore is no failed backup.
        #expect(history.activeAlerts.isEmpty)
        #expect(await f.pings().count == pingsBefore)
    }

    /// A restore the agent didn't survive is told as any other restore ending is: once, on the start that finds it, with
    /// what became of its folder as the window says it. Later starts say nothing more.
    @Test func anInterruptedRestoreFoundOnStartIsNotifiedOnce() async throws {
        let f = try await fixture()
        defer { f.remove() }
        let id = try await backUp(f)
        let selection = try request(f, id, source(f) + "/d").selection
        let folder = downloads(f).appendingPathComponent("Restored d")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "half".write(to: folder.appendingPathComponent("one"), atomically: true, encoding: .utf8)
        let record = RunRecord(
            id: UUID(), planID: f.planID, operation: .restore(selection.items), trigger: .manual, startedAt: f.clock.now,
            endedAt: f.clock.now, outcome: .interrupted, summary: nil, logFile: "")
        try await f.state.updateHistory(f.planID) {
            $0.runningRecord = record
            $0.runningRecordID = record.id
            $0.runningRestore = RunningRestore(destination: folder.path, snapshotTime: Self.snapshotTime)
        }
        let planName = await f.plan().name

        let notifier = FakeNotifier(authorised: true)
        let (state, runner) = await f.reloaded()
        await state.attach(notifier: notifier, log: { _ in }, locale: Locale(identifier: "en_AU"))
        await runner.recoverAfterStart()
        await state.eventNotesDelivered()

        let restoreNotes = await notifier.posted.filter { $0.identifier == "restore.\(f.planID.uuidString)" }
        #expect(restoreNotes.map(\.title) == ["The restore was interrupted — \(planName)"])
        #expect(restoreNotes.map(\.body) == ["What had arrived is in “Restored d (incomplete)” in Downloads."])
        let report = try #require(try await state.runInputs(f.planID).history.lastRestore)
        #expect(restoreNotes.first == AlertContent.restoreEnded(
            plan: await f.plan(), report: report, locale: Locale(identifier: "en_AU")))

        let later = FakeNotifier(authorised: true)
        let (againState, againRunner) = await f.reloaded()
        await againState.attach(notifier: later, log: { _ in }, locale: Locale(identifier: "en_AU"))
        await againRunner.recoverAfterStart()
        await againState.eventNotesDelivered()
        #expect(await later.posted.filter { $0.identifier.hasPrefix("restore.") }.isEmpty)
    }

    /// The marker is read from state.json: recovery acts only on a folder a restore of this agent's could have made,
    /// and never renames or removes one that isn't provably an unfinished restore's.
    @Test func recoveryLeavesAloneAFolderItCannotBeSureOf() async throws {
        let f = try await fixture()
        defer { f.remove() }
        // No run was in progress, so the restore finished: its folder, though still marked, is complete.
        let finished = downloads(f).appendingPathComponent("Restored done")
        try FileManager.default.createDirectory(at: finished, withIntermediateDirectories: true)
        try "all".write(to: finished.appendingPathComponent("file"), atomically: true, encoding: .utf8)
        try await f.state.updateHistory(f.planID) {
            $0.runningRestore = RunningRestore(destination: finished.path, snapshotTime: Self.snapshotTime)
        }
        var (state, runner) = await f.reloaded()
        await runner.recoverAfterStart()
        #expect(folders(f) == ["Restored done"])
        #expect(try await state.runInputs(f.planID).history.runningRestore == nil)

        // A marker naming a folder outside Downloads, or one not named as a restore's, is never acted on.
        let elsewhere = f.home.appendingPathComponent("Documents")
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try "mine".write(to: elsewhere.appendingPathComponent("file"), atomically: true, encoding: .utf8)
        let misnamed = downloads(f).appendingPathComponent("Holiday photos")
        try FileManager.default.createDirectory(at: misnamed, withIntermediateDirectories: true)
        try "mine".write(to: misnamed.appendingPathComponent("file"), atomically: true, encoding: .utf8)
        let selection = try #require(RestoreSelection(snapshotID: String(repeating: "ab", count: 32), path: nil))
        for folder in [elsewhere, misnamed] {
            let record = RunRecord(
                id: UUID(), planID: f.planID, operation: .restore(selection.items), trigger: .manual, startedAt: f.clock.now,
                endedAt: f.clock.now, outcome: .interrupted, summary: nil, logFile: "")
            try await state.updateHistory(f.planID) {
                $0.runningRecord = record
                $0.runningRecordID = record.id
                $0.runningRestore = RunningRestore(destination: folder.path, snapshotTime: Self.snapshotTime)
            }
            (state, runner) = await f.reloaded()
            await runner.recoverAfterStart()
            let history = try await state.runInputs(f.planID).history
            #expect(history.lastRestore?.ending == .interrupted)
            #expect(history.lastRestore?.destination == nil)
            #expect(history.runningRestore == nil)
        }
        #expect(folders(f) == ["Holiday photos", "Restored done"])
        #expect(FileManager.default.fileExists(atPath: elsewhere.appendingPathComponent("file").path))
    }

    // MARK: Several items (browsing, 8 Dec 2026)

    private func restoreSeveral(_ f: RunnerFixture, _ id: String, _ paths: [String]) async throws -> RestoreReport {
        let selection = try #require(RestoreSelection(snapshotID: id, paths: paths))
        _ = try await f.state.startRestore(RestoreRequest(planID: f.planID, selection: selection, snapshotTime: Self.snapshotTime))
        return try #require(await f.runner.waitForRestore(planID: f.planID))
    }

    @Test func severalItemsArriveBelowTheFolderTheyShareAndHistoryKeepsASummary() async throws {
        let f = try await fixture()
        defer { f.remove() }
        try f.write("d/sub/top.txt", "another top")
        let id = try await backUp(f)
        let paths = [source(f) + "/top.txt", source(f) + "/d/sub/top.txt", source(f) + "/d/we[i]rd *?.txt"]

        let report = try await restoreSeveral(f, id, paths)

        guard case .restored = report.ending else {
            Issue.record("ended \(report.ending)")
            return
        }
        let folder = URL(fileURLWithPath: try #require(report.destination))
        #expect(folder.lastPathComponent.hasPrefix("Restored 3 items "))
        #expect(subpaths(folder) == ["d", "d/sub", "d/sub/top.txt", "d/we[i]rd *?.txt", "top.txt"])
        #expect(try String(contentsOf: folder.appendingPathComponent("d/sub/top.txt"), encoding: .utf8) == "another top")
        let summary = RestoreItems(snapshotID: id, sharedFolder: source(f), count: 3, names: ["top.txt", "top.txt", "we[i]rd *?.txt"])
        #expect(report.items == summary)
        let history = await f.history()
        #expect(history.recent.first?.operation == .restore(summary))
        #expect(history.lastRestore?.items == summary)
        // The run's log has the command, with every item.
        let log = try String(contentsOf: f.logs.appendingPathComponent(try #require(history.recent.first?.logFile)), encoding: .utf8)
        #expect(log.contains("--include=/d/sub/top.txt"))
    }

    @Test func anItemTheBackupDoesNotHoldIsReportedAndTheFolderMarked() async throws {
        let f = try await fixture()
        defer { f.remove() }
        let id = try await backUp(f)

        let report = try await restoreSeveral(f, id, [source(f) + "/top.txt", source(f) + "/d/gone.txt"])

        guard case .withFailures(_, let failed, 0) = report.ending else {
            Issue.record("ended \(report.ending)")
            return
        }
        #expect(failed == [RestoreFailedItem(path: source(f) + "/d/gone.txt", message: "Not in this backup")])
        #expect(folders(f).count == 1 && folders(f)[0].hasSuffix(" (incomplete)"))
        #expect(subpaths(URL(fileURLWithPath: try #require(report.destination))) == ["top.txt"])
        guard case .failed(_, "1 item couldn’t be restored")? = await f.history().recent.first?.outcome else {
            Issue.record("recorded \(String(describing: await f.history().recent.first?.outcome))")
            return
        }
    }
}
