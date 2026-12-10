import CryptoKit
import Foundation
import Testing
import TestSupport
@testable import AgentCore
import RestoreyCore

/// Reading a backup's contents into an index (design of 8 Dec 2026) against the vendored restic and a real temporary
/// repository: what the index holds, when restic runs, and how reads sit beside one another, a Clear, a delete and a
/// drain.
@Suite(.runsRestic, .serialized)
struct IndexRunnerTests {
    private func fixture() async throws -> RunnerFixture {
        let f = try await RunnerFixture.make(origin: .created)
        try FileManager.default.createDirectory(at: f.source.appendingPathComponent("d/sub"), withIntermediateDirectories: true)
        try f.write("d/one.txt", "one")
        try f.write("d/sub/two.txt", "two")
        try f.write("d/tab\tname", "t")
        try f.write("top.txt", "top")
        return f
    }

    private func backUp(_ f: RunnerFixture) async throws -> String {
        let record = try await f.runner.runBackup(planID: f.planID, trigger: .manual)
        guard case .success(let id?) = record.outcome else { throw Problem("the seed backup ended \(record.outcome)") }
        return id
    }

    private struct Problem: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    private func caches(_ f: RunnerFixture) -> URL { f.cache.deletingLastPathComponent() }

    private func file(_ f: RunnerFixture, _ id: String) -> URL {
        SnapshotIndex.url(caches: caches(f), planID: f.planID, snapshotID: id)
    }

    private func listings(_ f: RunnerFixture) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: SnapshotIndex.directory(caches: caches(f), planID: f.planID).path)) ?? []).sorted()
    }

    /// The plan's listing key as the agent keeps it, or nil before it has made one.
    private func listingKey(_ f: RunnerFixture) throws -> SymmetricKey? {
        try f.secrets.read(.listingKey(f.planID)).flatMap(SnapshotIndex.key(fromText:))
    }

    /// The listing for `id`, opened with the plan's key.
    private func readIndex(_ f: RunnerFixture, _ id: String) throws -> [IndexEntry] {
        try SnapshotIndex.read(file(f, id), key: try #require(try listingKey(f)), planID: f.planID, expecting: id)
    }

    private func request(_ f: RunnerFixture, _ id: String) -> IndexRequest {
        IndexRequest(planID: f.planID, snapshotID: id, itemCount: nil)
    }

    /// What restic itself lists for the backup, read the same way.
    private func resticLists(_ f: RunnerFixture, _ id: String) async throws -> [IndexEntry] {
        let lines = Locked<[IndexEntry]>([])
        let done = try await f.restic(
            .backup, rawLines: { line in if let entry = LsNode.entry(fromLine: line) { lines.mutate { $0.append(entry) } } },
            transform: { $0.arguments = ["ls", "--json", "--cache-dir", f.cache.path, "--no-lock", "--", id] })
        #expect(done.exitCode == 0)
        return lines.value
    }

    /// Makes the helper hold restic at the password until `go` exists. A stop still ends the read promptly, but a test
    /// never relies on that: it releases straight after the stop has been asked for (`stopAsked`).
    private func holdRestic(_ f: RunnerFixture) throws -> URL {
        let go = f.root.appendingPathComponent("go")
        let password = f.root.appendingPathComponent("password").path
        try "#!/bin/sh\nwhile [ ! -f '\(go.path)' ]; do sleep 0.05; done\ncat '\(password)'\n"
            .write(to: f.helper, atomically: true, encoding: .utf8)
        return go
    }

    private func resticRunning(_ f: RunnerFixture) async -> Bool {
        !(await f.supervisor.all().isEmpty)
    }

    private func reading(_ f: RunnerFixture, _ id: String) async -> Bool {
        guard await f.state.status().indexing?.snapshotID == id else { return false }
        return await resticRunning(f)
    }

    private func release(_ go: URL) { FileManager.default.createFile(atPath: go.path, contents: nil) }

    /// The read of `id` has been asked to stop, or has already ended.
    private func stopAsked(_ f: RunnerFixture, _ id: String) async -> Bool {
        guard let current = await f.runner.indexRead, current.request.snapshotID == id else { return true }
        return current.handle.intent != nil
    }

    private func modified(_ url: URL) throws -> Date {
        try #require(try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date)
    }

    @Test func theIndexHoldsExactlyWhatResticLists() async throws {
        let f = try await fixture()
        defer { f.remove() }
        let id = try await backUp(f)
        let recordsBefore = await f.history().recent.count

        try await f.runner.indexSnapshot(request(f, id), for: .window)

        let entries = try readIndex(f, id)
        #expect(entries == (try await resticLists(f, id)))
        #expect(entries.contains { $0.name == "tab\tname" && $0.kind == .file })
        #expect(listings(f) == ["\(id).listing"])
        // Not a run of the plan: nothing in History, no lock left, and the status is quiet again.
        #expect(await f.history().recent.count == recordsBefore)
        #expect(f.lockFiles().isEmpty)
        #expect(await f.state.status().indexing == nil)
    }

    @Test func aBackupAlreadyIndexedIsNotReadAgain() async throws {
        let f = try await fixture()
        defer { f.remove() }
        let id = try await backUp(f)
        try await f.runner.indexSnapshot(request(f, id), for: .window)
        // restic would fail at the password now: a second request must not start it.
        try "#!/bin/sh\nexit 1\n".write(to: f.helper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -5000)], ofItemAtPath: file(f, id).path)

        try await f.runner.indexSnapshot(request(f, id), for: .window)

        let used = try #require(try FileManager.default.attributesOfItem(atPath: file(f, id).path)[.modificationDate] as? Date)
        #expect(abs(used.timeIntervalSinceNow) < 60)
    }

    @Test func aDamagedListingIsReadAgain() async throws {
        let f = try await fixture()
        defer { f.remove() }
        let id = try await backUp(f)
        try FileManager.default.createDirectory(at: file(f, id).deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not an index".utf8).write(to: file(f, id))

        try await f.runner.indexSnapshot(request(f, id), for: .window)

        #expect(try readIndex(f, id).count > 3)
    }

    @Test func itReadsWhileTheRepositorysQueueIsHeldAndReportsProgress() async throws {
        let f = try await fixture()
        defer { f.remove() }
        let id = try await backUp(f)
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
        let go = try holdRestic(f)
        let reading = Task { try await f.runner.indexSnapshot(IndexRequest(planID: f.planID, snapshotID: id, itemCount: 9), for: .window) }
        #expect(await eventually { await f.state.status().indexing != nil })
        #expect(await f.state.status().indexing == IndexProgress(planID: f.planID, snapshotID: id, read: 0, expected: 9))
        release(go)
        try await reading.value
        #expect(try readIndex(f, id).count > 3)
        #expect(await f.state.status().indexing == nil)
        gate.open()
        await held.value
    }

    @Test func aReadThatFailsLeavesNoFileAndSaysWhy() async throws {
        let f = try await fixture()
        defer { f.remove() }
        let id = try await backUp(f)
        try "not-the-password".write(to: f.root.appendingPathComponent("password"), atomically: true, encoding: .utf8)

        await #expect(throws: AgentError.self) { try await f.runner.indexSnapshot(request(f, id), for: .window) }

        #expect(listings(f).isEmpty)
        #expect(await f.history().stoppedReason == nil)
        #expect(await f.state.status().indexing == nil)
    }

    @Test func itIsRefusedWhileDrainingForAnUnknownPlanAndForAnIDThatIsNotOne() async throws {
        let f = try await fixture()
        defer { f.remove() }
        let id = try await backUp(f)
        await #expect(throws: AgentError.self) {
            try await f.runner.indexSnapshot(IndexRequest(planID: f.planID, snapshotID: "latest", itemCount: nil), for: .window)
        }
        await #expect(throws: AgentError.unknownPlan) {
            try await f.runner.indexSnapshot(IndexRequest(planID: UUID(), snapshotID: id, itemCount: nil), for: .window)
        }
        #expect(await f.state.prepareForRestart())
        await #expect(throws: AgentError.draining) { try await f.runner.indexSnapshot(request(f, id), for: .window) }
        #expect(listings(f).isEmpty)
    }

    @Test func theWindowsRequestGoesAheadOfTheSettingsAndThatOneIsReadAfterwards() async throws {
        let f = try await fixture()
        defer { f.remove() }
        let first = try await backUp(f)
        try f.write("more.txt", "more")
        let second = try await backUp(f)
        let go = try holdRestic(f)
        defer { release(go) }

        await f.runner.queueIndex(request(f, first))
        #expect(await eventually { await reading(f, first) })
        let window = Task { try await f.runner.indexSnapshot(request(f, second), for: .window) }
        // The window's request stops the setting's read.
        #expect(await eventually { await stopAsked(f, first) })
        release(go)
        try await window.value
        #expect(FileManager.default.fileExists(atPath: file(f, second).path))
        await f.runner.settingIndexesFinished()
        #expect(listings(f) == [first, second].map { "\($0).listing" }.sorted())
        // The window's backup was read first, and the one it displaced afterwards.
        #expect(try modified(file(f, second)) <= (try modified(file(f, first))))
    }

    @Test func aWindowClosedWhileItsRequestWaitsStartsNoRead() async throws {
        let f = try await fixture()
        defer { f.remove() }
        let first = try await backUp(f)
        try f.write("more.txt", "more")
        let second = try await backUp(f)
        let go = try holdRestic(f)
        defer { release(go) }

        await f.runner.queueIndex(request(f, first))
        #expect(await eventually { await reading(f, first) })
        let window = Task { try await f.runner.indexSnapshot(request(f, second), for: .window) }
        // Closed while the request waits for the setting's read to end, or once its own read has begun: either way
        // the window's backup isn't read and the setting's is, afterwards.
        #expect(await eventually { await stopAsked(f, first) })
        await f.runner.cancelIndexing(for: .window)
        release(go)

        await #expect(throws: AgentError.self) { try await window.value }
        await f.runner.settingIndexesFinished()
        // Only the setting's backup, read again once the window had gone.
        #expect(listings(f) == ["\(first).listing"])
    }

    @Test func theWindowAskingForTheBackupTheSettingIsReadingJoinsThatRead() async throws {
        let f = try await fixture()
        defer { f.remove() }
        let id = try await backUp(f)
        let go = try holdRestic(f)
        defer { release(go) }

        await f.runner.queueIndex(request(f, id))
        #expect(await eventually { await reading(f, id) })
        let window = Task { try await f.runner.indexSnapshot(request(f, id), for: .window) }
        #expect(await eventually { await f.runner.indexRead?.requester == .window })
        // Closing the window hands the read back to the setting instead of stopping it.
        await f.runner.cancelIndexing(for: .window)
        #expect(await f.runner.indexRead?.handle.intent == nil)
        release(go)

        try await window.value
        await f.runner.settingIndexesFinished()
        #expect(listings(f) == ["\(id).listing"])
    }

    @Test func closingTheWindowStopsItsReadAndLeavesTheSettingsAlone() async throws {
        let f = try await fixture()
        defer { f.remove() }
        let id = try await backUp(f)
        let go = try holdRestic(f)
        defer { release(go) }

        let window = Task { try await f.runner.indexSnapshot(request(f, id), for: .window) }
        #expect(await eventually { await resticRunning(f) })
        await f.runner.cancelIndexing(for: .window)
        release(go)
        await #expect(throws: AgentError.self) { try await window.value }
        #expect(listings(f).isEmpty)

        // A read the setting started isn't the window's to stop.
        try FileManager.default.removeItem(at: go)
        await f.runner.queueIndex(request(f, id))
        #expect(await eventually { await resticRunning(f) })
        await f.runner.cancelIndexing(for: .window)
        release(go)
        await f.runner.settingIndexesFinished()
        #expect(listings(f) == ["\(id).listing"])
    }

    @Test func deletingThePlanStopsAReadAndRemovesItsListings() async throws {
        let f = try await fixture()
        defer { f.remove() }
        let first = try await backUp(f)
        try await f.runner.indexSnapshot(request(f, first), for: .window)
        try f.write("more.txt", "more")
        let second = try await backUp(f)
        let go = try holdRestic(f)
        defer { release(go) }
        let reading = Task { try await f.runner.indexSnapshot(request(f, second), for: .window) }
        #expect(await eventually { await resticRunning(f) })

        let deletion = Task { try await f.state.deletePlan(f.planID) }
        #expect(await eventually { await stopAsked(f, second) })
        release(go)
        #expect(try await deletion.value.plans.isEmpty)
        await #expect(throws: AgentError.self) { try await reading.value }
        #expect(listings(f).isEmpty)
    }

    /// A read isn't a run of the plan: Pause Backups and Cancel Backup are about backups and leave it alone, and Cancel
    /// Backup with only a read under way has nothing to cancel (final review I2).
    @Test func pauseBackupsAndCancelBackupLeaveARead() async throws {
        let f = try await fixture()
        defer { f.remove() }
        let id = try await backUp(f)
        let go = try holdRestic(f)
        defer { release(go) }
        let reading = Task { try await f.runner.indexSnapshot(request(f, id), for: .window) }
        #expect(await eventually { await resticRunning(f) })

        let cancelled = try await f.state.cancel(f.planID)
        #expect(cancelled.outcome == .nothingToCancel)
        _ = try await f.state.pause(f.planID, for: .oneHour)
        #expect(await f.runner.indexRead?.handle.intent == nil)
        release(go)

        try await reading.value
        #expect(listings(f) == ["\(id).listing"])
    }

    /// The system stopping the agent still stops a read, and a drain still waits for one.
    @Test func theSystemStopStopsAReadAndADrainWaitsForOne() async throws {
        let f = try await fixture()
        defer { f.remove() }
        let first = try await backUp(f)
        let go = try holdRestic(f)
        defer { release(go) }
        let stopped = Task { try await f.runner.indexSnapshot(request(f, first), for: .window) }
        #expect(await eventually { await resticRunning(f) })
        await f.runner.interruptAll(.systemStop, killAfter: .seconds(5))
        #expect(await stopAsked(f, first))
        release(go)
        await #expect(throws: AgentError.self) { try await stopped.value }
        #expect(listings(f).isEmpty)

        try FileManager.default.removeItem(at: go)
        let again = Task { try await f.runner.indexSnapshot(request(f, first), for: .window) }
        #expect(await eventually { await reading(f, first) })
        let drained = Locked(false)
        let drain = Task {
            let flushed = await f.state.prepareForRestart()
            drained.mutate { $0 = true }
            return flushed
        }
        try await Task.sleep(for: .milliseconds(300))
        #expect(!drained.value)
        release(go)
        try await again.value
        _ = await drain.value
        #expect(drained.value)
    }

    @Test func clearStopsAReadAndRemovesTheListingsAndTheCacheLineCountsThem() async throws {
        let f = try await fixture()
        defer { f.remove() }
        let first = try await backUp(f)
        try await f.runner.indexSnapshot(request(f, first), for: .window)
        let size = try #require(try FileManager.default.attributesOfItem(atPath: file(f, first).path)[.size] as? NSNumber).int64Value
        await f.runner.measureCacheSize(force: true)
        await f.runner.cacheSizeMeasured()
        let withListing = try #require(await f.state.status().resticCacheBytes)
        try f.write("more.txt", "more")
        let second = try await backUp(f)
        let go = try holdRestic(f)
        defer { release(go) }
        let reading = Task { try await f.runner.indexSnapshot(request(f, second), for: .window) }
        #expect(await eventually { await resticRunning(f) })

        let clearing = Task { try await f.runner.clearResticCache() }
        #expect(await eventually { await stopAsked(f, second) })
        release(go)
        try await clearing.value
        await #expect(throws: AgentError.self) { try await reading.value }
        #expect(listings(f).isEmpty)
        let cleared = try #require(await f.state.status().resticCacheBytes)
        #expect(withListing - cleared >= size)
    }

    /// A Clear refused (here because the repository's queue has a turn, as during a backup) leaves a read alone: reads
    /// are stopped only once the clear is going ahead (final review, Minor 4).
    @Test func aRefusedClearLeavesAReadAlone() async throws {
        let f = try await fixture()
        defer { f.remove() }
        let id = try await backUp(f)
        let go = try holdRestic(f)
        defer { release(go) }
        let reading = Task { try await f.runner.indexSnapshot(request(f, id), for: .window) }
        #expect(await eventually { await resticRunning(f) })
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

        await #expect(throws: AgentError.cacheBusy) { try await f.runner.clearResticCache() }
        #expect(await f.runner.indexRead?.handle.intent == nil)

        gate.open()
        await held.value
        release(go)
        try await reading.value
        #expect(listings(f) == ["\(id).listing"])
    }

    /// A window's read asked for while a Clear is under way waits for it, and then reads: the clear isn't refused for
    /// a backup that isn't running, and the read isn't refused or removed half-written (final review, Minor 9).
    @Test func aReadAskedForDuringAClearWaitsForItThenReads() async throws {
        let restic = try ResticBinary.require()
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("restorey-clear-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let stub = scratch.appendingPathComponent("restic.sh")
        // The first `restic ls` ignores SIGINT, so the clear is held while it stops it; later ones take a second.
        try """
            #!/bin/sh
            if [ "$1" = ls ]; then
              if mkdir '\(scratch.path)/first' 2>/dev/null; then
                trap '' INT
                touch '\(scratch.path)/trapped'
                while :; do sleep 0.05; done
              fi
              sleep 1
            fi
            exec '\(restic.path)' "$@"

            """.write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
        let f = try await RunnerFixture.make(origin: .created, executable: stub, gracePeriod: .seconds(2))
        defer { f.remove() }
        try f.write("top.txt", "top")
        let first = try await backUp(f)
        try f.write("more.txt", "more")
        let second = try await backUp(f)
        let stopped = Task { try await f.runner.indexSnapshot(request(f, first), for: .window) }
        let trapped = scratch.appendingPathComponent("trapped").path
        #expect(await eventually { FileManager.default.fileExists(atPath: trapped) })

        let clearing = Task { try await f.runner.clearResticCache() }
        #expect(await eventually { await stopAsked(f, first) })
        let asked = Task { try await f.runner.loadIndex(request(f, second)) }

        try await clearing.value
        await #expect(throws: AgentError.self) { try await stopped.value }
        #expect(!(try await asked.value).isEmpty)
        #expect(listings(f) == ["\(second).listing"])
    }

    /// A list of backups being fetched for Restore Files refuses a Clear with its own sentence, not a backup's, and the
    /// read beside it is left alone.
    @Test func aListOfBackupsBeingFetchedRefusesAClearWithItsOwnSentence() async throws {
        let f = try await fixture()
        defer { f.remove() }
        _ = try await backUp(f)
        let go = try holdRestic(f)
        defer { release(go) }
        let listing = Task { try await f.state.listSnapshots(f.planID) }
        #expect(await eventually { await resticRunning(f) })

        await #expect(throws: AgentError.cacheBusyListing) { try await f.runner.clearResticCache() }
        #expect(AgentError.cacheBusyListing.message == "Restore Files is fetching a list of backups. Try again in a moment.")

        release(go)
        #expect(try await listing.value.entries.count == 1)
        try await f.runner.clearResticCache()
    }

    // MARK: "Keep new backups ready to browse"

    private func keepReady(_ f: RunnerFixture, _ on: Bool) async throws {
        _ = try await f.state.saveRestoreSettings(RestoreSettings(keepNewBackupsReady: on))
    }

    /// Makes the helper hold only `restic ls` (the read) at the password until `go` exists; backups pass straight
    /// through. The helper's parent is the restic asking for the password, so its arguments say which command it is.
    private func holdListing(_ f: RunnerFixture) throws -> URL {
        let go = f.root.appendingPathComponent("go")
        let password = f.root.appendingPathComponent("password").path
        try """
            #!/bin/sh
            case " $(ps -o args= -p $PPID) " in
              *" ls "*) while [ ! -f '\(go.path)' ]; do sleep 0.05; done ;;
            esac
            cat '\(password)'

            """.write(to: f.helper, atomically: true, encoding: .utf8)
        return go
    }

    @Test func withTheSettingOnABackupIsFollowedByItsIndex() async throws {
        let f = try await fixture()
        defer { f.remove() }
        try await keepReady(f, true)

        let id = try await backUp(f)
        await f.runner.settingIndexesFinished()

        #expect(listings(f) == ["\(id).listing"])
        #expect(try readIndex(f, id) == (try await resticLists(f, id)))
        // The read is never a record of its own: History holds the backup's records only.
        #expect(!(await f.history().recent.contains { if case .listContents = $0.operation { true } else { false } }))
    }

    @Test func withTheSettingOffOrNoSnapshotMadeNothingIsRead() async throws {
        let f = try await fixture()
        defer { f.remove() }
        _ = try await backUp(f)
        await f.runner.settingIndexesFinished()
        #expect(listings(f).isEmpty, "off by default")

        // On, a backup that made no snapshot (here it failed at the password) leaves nothing new to read.
        try await keepReady(f, true)
        let passwordFile = f.root.appendingPathComponent("password")
        let password = try String(contentsOf: passwordFile, encoding: .utf8)
        try "not-the-password".write(to: passwordFile, atomically: true, encoding: .utf8)
        try f.write("changed.txt", "changed")
        let failed = try await f.runner.runBackup(planID: f.planID, trigger: .manual)
        #expect(!PlanRunner.madeSnapshot(failed.outcome))
        await f.runner.settingIndexesFinished()
        #expect(listings(f).isEmpty)
        try password.write(to: passwordFile, atomically: true, encoding: .utf8)

        // Turned off again, a backup that did make one isn't read either.
        try await keepReady(f, false)
        try f.write("more.txt", "more")
        _ = try await backUp(f)
        await f.runner.settingIndexesFinished()
        #expect(listings(f).isEmpty)
    }

    /// Only backups made while it is on: the ones from before stay unread until browsed.
    @Test func turningTheSettingOnReadsNothingOlder() async throws {
        let f = try await fixture()
        defer { f.remove() }
        let old = try await backUp(f)

        try await keepReady(f, true)
        await f.runner.settingIndexesFinished()
        #expect(listings(f).isEmpty)

        try f.write("more.txt", "more")
        let new = try await backUp(f)
        await f.runner.settingIndexesFinished()
        #expect(listings(f) == ["\(new).listing"])
        #expect(!listings(f).contains("\(old).listing"))
    }

    /// The read never holds a backup up: the backup's run ends while it is under way, and the next backup runs beside it.
    @Test func theNextBackupStartsWithoutWaitingForTheRead() async throws {
        let f = try await fixture()
        defer { f.remove() }
        try await keepReady(f, true)
        let go = try holdListing(f)
        defer { release(go) }

        let first = try await backUp(f)
        #expect(await eventually { await reading(f, first) })
        try f.write("more.txt", "more")
        let second = try await backUp(f)
        #expect(await reading(f, first), "the first backup's read is still held")

        release(go)
        await f.runner.settingIndexesFinished()
        #expect(listings(f) == [first, second].map { "\($0).listing" }.sorted())
    }

    @Test func listingAPlansBackupsRemovesListingsOfBackupsThatHaveGone() async throws {
        let f = try await fixture()
        defer { f.remove() }
        let id = try await backUp(f)
        try await f.runner.indexSnapshot(request(f, id), for: .window)
        let gone = SnapshotIndex.url(caches: caches(f), planID: f.planID, snapshotID: String(repeating: "0", count: 64))
        try Data("old".utf8).write(to: gone)

        let reply = try await f.state.listSnapshots(f.planID)

        #expect(reply.entries.map(\.id) == [id])
        // The backup's own count of files and folders, for the progress line.
        #expect(try #require(reply.entries.first?.itemCount) == (try readIndex(f, id)).count)
        #expect(await eventually { listings(f) == ["\(id).listing"] })
    }

    // MARK: Encrypted listings (owner, 8 Dec 2026)

    /// What the window gets: the listing's compressed contents, which parse to what restic lists, while the file on
    /// disk is the encrypted one. The key is in no log line, run log or reply.
    @Test func theAppsRequestReturnsTheContentsResticLists() async throws {
        let f = try await fixture()
        defer { f.remove() }
        let id = try await backUp(f)
        #expect(try listingKey(f) == nil, "no key until a listing is written")

        let contents = try await f.state.loadIndex(request(f, id))

        let packed = try SnapshotIndex.parse(compressed: contents, expecting: id)
        #expect((0..<packed.count).map { packed.entry($0) } == (try await resticLists(f, id)))
        #expect(try readIndex(f, id) == (try await resticLists(f, id)))
        let onDisk = try Data(contentsOf: file(f, id))
        #expect(onDisk != contents)
        #expect(onDisk.range(of: Data("top.txt".utf8)) == nil)
        // Asked again, the same contents from the kept file, with restic unable to start.
        try "#!/bin/sh\nexit 1\n".write(to: f.helper, atomically: true, encoding: .utf8)
        #expect(try await f.state.loadIndex(request(f, id)) == contents)

        let keyText = try #require(try f.secrets.read(.listingKey(f.planID)))
        #expect(!f.agentLog.value.contains { $0.contains(keyText) })
        #expect(contents.range(of: Data(keyText.utf8)) == nil)
        let logs = FileManager.default.enumerator(at: f.logs, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
        for log in logs {
            guard let data = try? Data(contentsOf: log) else { continue }
            #expect(data.range(of: Data(keyText.utf8)) == nil, "\(log.lastPathComponent)")
        }
    }

    @Test func theAppsRequestIsRefusedWhileDrainingAndForAnUnknownPlan() async throws {
        let f = try await fixture()
        defer { f.remove() }
        let id = try await backUp(f)
        await #expect(throws: AgentError.unknownPlan) {
            try await f.state.loadIndex(IndexRequest(planID: UUID(), snapshotID: id, itemCount: nil))
        }
        #expect(await f.state.prepareForRestart())
        await #expect(throws: AgentError.draining) { try await f.state.loadIndex(request(f, id)) }
        #expect(listings(f).isEmpty)
        #expect(try listingKey(f) == nil)
    }

    @Test func theKeyIsMadeOnceAndKeptForThePlansListings() async throws {
        let f = try await fixture()
        defer { f.remove() }
        let first = try await backUp(f)
        try await f.runner.indexSnapshot(request(f, first), for: .window)
        let keyText = try #require(try f.secrets.read(.listingKey(f.planID)))
        try f.write("more.txt", "more")
        let second = try await backUp(f)

        try await f.runner.indexSnapshot(request(f, second), for: .window)

        #expect(try f.secrets.read(.listingKey(f.planID)) == keyText)
        #expect(try readIndex(f, first).count > 3)
        #expect(try readIndex(f, second).count > 3)
    }

    /// A key replaced (or lost) makes the plan's listings unopenable: each is discarded and read again under the key
    /// there is now, never shown.
    @Test func aListingWhoseKeyWasReplacedIsReadAgain() async throws {
        let f = try await fixture()
        defer { f.remove() }
        let id = try await backUp(f)
        try await f.runner.indexSnapshot(request(f, id), for: .window)
        let before = try Data(contentsOf: file(f, id))
        try f.secrets.write(SnapshotIndex.text(of: SnapshotIndex.makeKey()), for: .listingKey(f.planID))

        let contents = try await f.state.loadIndex(request(f, id))

        #expect(try Data(contentsOf: file(f, id)) != before)
        #expect(try readIndex(f, id) == (try await resticLists(f, id)))
        #expect(try SnapshotIndex.parse(compressed: contents, expecting: id).count == (try readIndex(f, id)).count)

        // And with the key gone altogether: a new one is made and the backup read again.
        try f.secrets.delete(.listingKey(f.planID))
        try await f.runner.indexSnapshot(request(f, id), for: .window)
        #expect(try readIndex(f, id).count > 3)
    }

    /// A listing written another way (before encryption, or by another plan) is replaced, not shown.
    @Test func aListingFromBeforeEncryptionIsReadAgain() async throws {
        let f = try await fixture()
        defer { f.remove() }
        let id = try await backUp(f)
        var plain = Data("RLST".utf8)
        withUnsafeBytes(of: UInt32(1).littleEndian) { plain.append(contentsOf: $0) }
        plain += Data(id.utf8)
        withUnsafeBytes(of: UInt16(0).littleEndian) { plain.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt64(0).littleEndian) { plain.append(contentsOf: $0) }
        try FileManager.default.createDirectory(at: file(f, id).deletingLastPathComponent(), withIntermediateDirectories: true)
        try ((plain as NSData).compressed(using: .lzfse) as Data).write(to: file(f, id))

        let contents = try await f.state.loadIndex(request(f, id))

        #expect(try SnapshotIndex.parse(compressed: contents, expecting: id).count > 3)
    }

    @Test func deletingThePlanDeletesItsListingKeyAndListings() async throws {
        let f = try await fixture()
        defer { f.remove() }
        let id = try await backUp(f)
        try await f.runner.indexSnapshot(request(f, id), for: .window)
        #expect(try listingKey(f) != nil)

        _ = try await f.state.deletePlan(f.planID)

        #expect(try f.secrets.read(.listingKey(f.planID)) == nil)
        #expect(listings(f).isEmpty)
    }

    /// The recovery kit holds what restores the backups, and the listing key restores nothing: it is never in it, nor
    /// can a save replace it.
    @Test func theListingKeyIsNeverInTheRecoveryKitNorSaved() async throws {
        let f = try await fixture()
        defer { f.remove() }
        let id = try await backUp(f)
        try await f.runner.indexSnapshot(request(f, id), for: .window)
        let keyText = try #require(try f.secrets.read(.listingKey(f.planID)))

        let kit = try await f.state.recoveryKit(f.planID)

        #expect(!kit.secrets.contains { if case .listingKey = $0.key { true } else { false } })
        #expect(!kit.secrets.contains { $0.value.contains(keyText) })
        #expect(kit.secrets.map(\.key) == (await f.plan()).credentialKeys)

        let plan = await f.plan()
        await #expect(throws: AgentError.self) {
            _ = try await f.state.savePlan(SavePlanRequest(
                plan: plan, secrets: [SecretEntry(key: .listingKey(f.planID), value: SnapshotIndex.text(of: SnapshotIndex.makeKey()))]))
        }
        #expect(try f.secrets.read(.listingKey(f.planID)) == keyText)
        // An ordinary save leaves it as it was, and a save that fails puts back only what it was sent.
        _ = try await f.state.savePlan(SavePlanRequest(plan: plan, secrets: []))
        #expect(try f.secrets.read(.listingKey(f.planID)) == keyText)
    }

    /// A key that can't be read stops the read with a sentence before any file is written.
    @Test func aKeyThatCannotBeKeptStopsTheReadAndWritesNothing() async throws {
        let f = try await fixture()
        defer { f.remove() }
        let id = try await backUp(f)
        f.countingSecrets.failReads(of: SecretKey.listingKey(f.planID).account)

        await #expect(throws: AgentError.self) { try await f.state.loadIndex(request(f, id)) }

        #expect(listings(f).isEmpty)
        #expect(await f.state.status().indexing == nil)
    }
}
