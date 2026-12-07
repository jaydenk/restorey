import Foundation
import Synchronization
import Testing
import TestSupport
@testable import RestoreyCore

@Suite(.runsRestic) struct ResticProcessTests {
    private struct Snapshot: Decodable {
        let id: String
        let hostname: String
        let tags: [String]?
    }

    /// `snapshots --json` prints one JSON array, which the message parser reports as an unparseable line.
    private func snapshots(in run: Run) throws -> [Snapshot] {
        for case .unparseable(let line) in run.messages where line.hasPrefix("[") {
            return try JSONDecoder().decode([Snapshot].self, from: Data(line.utf8))
        }
        return []
    }

    /// Writes an executable script into `repo`'s scratch directory.
    /// A stand-in that exits 130 on SIGINT, as restic does. The handler is installed unsafe (run in the signal handler
    /// itself): Perl's usual deferred handler runs only between operations, so a SIGINT landing after `print` and
    /// before `sleep` enters the system call would wait out the whole sleep, and the test would see the grace
    /// period's SIGKILL instead. The test sends SIGINT the moment it reads "ready", right into that window.
    private static let honoursInterrupt = """
        use POSIX (); my $a = POSIX::SigAction->new(sub { POSIX::_exit(130) }); $a->safe(0); \
        POSIX::sigaction(POSIX::SIGINT, $a) or die; $| = 1; print "ready\\n"; sleep 1000;
        """

    private func script(
        _ body: String, in repo: TempRepository, name: String = "fake-restic", interpreter: String = "/bin/sh"
    ) throws -> URL {
        let url = repo.root.appendingPathComponent(name)
        try "#!\(interpreter)\n\(body)\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    @Test func initBackupSnapshotsRoundTrip() async throws {
        let repo = try TempRepository()
        defer { repo.remove() }
        try await repo.writeRandomFiles(count: 5, megabytes: 1)

        try await repo.initialise()
        let backup = try await repo.run(.backup)
        #expect(backup.termination.exitCode == 0, "\(backup.termination.stderrTail)")
        let snapshotID = try #require(backup.termination.summary?.snapshotID)
        #expect(backup.outcome == .success(snapshotID: snapshotID))
        #expect(backup.termination.summary?.totalFilesProcessed == 5)

        let listing = try await repo.run(.snapshots(allHosts: false))
        #expect(listing.outcome == .success(snapshotID: nil))
        let listed = try snapshots(in: listing)
        #expect(listed.count == 1)
        #expect(listed.first?.id.hasPrefix(String(snapshotID.prefix(8))) == true)
        #expect(listed.first?.hostname == "testhost")
        #expect(listed.first?.tags == [repo.snapshotTag])
    }

    @Test func progressMessagesStream() async throws {
        let repo = try TempRepository()
        defer { repo.remove() }
        // Throttled, so the backup lasts long enough for restic to report progress before it finishes.
        try await repo.writeRandomFiles(count: 3, megabytes: 10)
        repo.updatePlan { $0.uploadLimitKiB = 10_000 }
        try await repo.initialise()

        let backup = try await repo.run(.backup)
        #expect(backup.termination.exitCode == 0, "\(backup.termination.stderrTail)")
        let statusIndex = backup.messages.firstIndex { if case .status = $0 { true } else { false } }
        let summaryIndex = backup.messages.firstIndex { if case .summary = $0 { true } else { false } }
        let status = try #require(statusIndex, "no status message in \(backup.messages.count) messages")
        let summary = try #require(summaryIndex)
        #expect(status < summary)
    }

    @Test func environmentIsNotInherited() async throws {
        let repo = try TempRepository()
        defer { repo.remove() }
        setenv("RESTOREY_LEAK", "1", 1)
        defer { unsetenv("RESTOREY_LEAK") }
        // A stand-in for restic that prints the environment it was given.
        let fake = try script("exec /usr/bin/env", in: repo)
        var inv = try repo.invocation(.backup)
        inv.arguments.append("--dry-run")

        let run = try await repo.finish(repo.process(inv, executable: fake), op: .backup, log: MessageLog())
        var seen: [String: String] = [:]
        for case .unparseable(let line) in run.messages {
            guard let equals = line.firstIndex(of: "=") else { continue }
            seen[String(line[..<equals])] = String(line[line.index(after: equals)...])
        }
        #expect(seen["RESTOREY_LEAK"] == nil)
        #expect(seen["HOME"] == repo.home.path)
        #expect(seen["PATH"] == "/usr/bin:/bin")
        for (key, value) in inv.environment { #expect(seen[key] == value, "\(key) missing or changed") }
        // Whatever else is there was added by the shell or the system, not inherited from the test.
        let allowed = Set(inv.environment.keys).union(["HOME", "PATH", "PWD", "OLDPWD", "SHLVL", "_", "__CF_USER_TEXT_ENCODING"])
        #expect(Set(seen.keys).subtracting(allowed).isEmpty, "unexpected: \(Set(seen.keys).subtracting(allowed))")
    }

    @Test func interruptSendsSIGINTThenSIGKILL() async throws {
        let repo = try TempRepository()
        defer { repo.remove() }
        // Ignores SIGINT, so only SIGKILL stops it. perl sets the disposition itself, so this holds
        // whatever signal dispositions the test runner passed down.
        let stubborn = try script(
            "$| = 1; $SIG{INT} = 'IGNORE'; print \"ready\\n\"; sleep 1000;", in: repo, interpreter: "/usr/bin/perl")
        let process = repo.process(try repo.invocation(.backup), executable: stubborn)

        let (ready, readyContinuation) = AsyncStream<Void>.makeStream()
        let log = MessageLog()
        let running = Task {
            try await process.run {
                log.record($0)
                readyContinuation.yield()
            }
        }
        var readyIterator = ready.makeAsyncIterator()
        await readyIterator.next()

        let interruptedAt = ContinuousClock.now
        await process.interrupt(.pause)
        let termination = try await running.value
        let elapsed = ContinuousClock.now - interruptedAt

        #expect(elapsed > .seconds(9.5), "killed after \(elapsed), before the 10 s grace period")
        // The 10 s grace period plus 15 s of slack, against the 1000 s stub: a kill timer set to a longer grace (30 s,
        // say) fails, and a slow runner has to stall 15 s to.
        #expect(elapsed < .seconds(25), "took \(elapsed) to kill")
        #expect(termination.interruptIntent == .pause)
        #expect(termination.terminatedBySignal == SIGKILL)
        #expect(termination.killedByUs)
        #expect(termination.exitCode == 128 + SIGKILL)
        // Ruling R12: still a pause, not a failure.
        let outcome = classify(
            operation: .backup, exitCode: termination.exitCode, interruptedByUs: termination.interruptIntent,
            terminatedBySignal: termination.terminatedBySignal, killedByUs: termination.killedByUs,
            summary: nil, errors: [], exitErrorMessage: nil)
        #expect(outcome == .paused)
    }

    @Test func interruptHonouredBeforeTheGracePeriodIsNotKilled() async throws {
        let repo = try TempRepository()
        defer { repo.remove() }
        let polite = try script(
            Self.honoursInterrupt, in: repo, interpreter: "/usr/bin/perl")
        let process = repo.process(try repo.invocation(.backup), executable: polite)

        let (ready, readyContinuation) = AsyncStream<Void>.makeStream()
        let running = Task { try await process.run { _ in readyContinuation.yield() } }
        var readyIterator = ready.makeAsyncIterator()
        await readyIterator.next()

        let interruptedAt = ContinuousClock.now
        await process.interrupt(.cancel)
        let termination = try await running.value
        // Not killed after the grace period (which `terminatedBySignal == nil` below proves), and not the stub's 1000 s.
        #expect(ContinuousClock.now - interruptedAt < .seconds(60))
        #expect(termination.exitCode == 130)
        #expect(termination.terminatedBySignal == nil)
        #expect(termination.interruptIntent == .cancel)
    }

    @Test func pidIsSupervisedOnlyWhileRunning() async throws {
        let repo = try TempRepository()
        defer { repo.remove() }
        let sleeper = try script("echo ready\nexec /bin/sleep 1000", in: repo)
        let process = repo.process(try repo.invocation(.backup), executable: sleeper)
        #expect(await repo.supervisor.all().isEmpty)

        let (ready, readyContinuation) = AsyncStream<Void>.makeStream()
        let running = Task { try await process.run { _ in readyContinuation.yield() } }
        var readyIterator = ready.makeAsyncIterator()
        await readyIterator.next()

        // The first message has arrived, so the pid was recorded before it.
        let pids = await repo.supervisor.all()
        #expect(pids.count == 1)
        let pid = try #require(pids.first)
        let start = try #require(processInfo(pid: pid)).startTime
        #expect(await repo.supervisor.isSupervised(pid: pid, planID: repo.planID, startTime: start))
        #expect(await !repo.supervisor.isSupervised(pid: pid, planID: UUID(), startTime: start))

        await process.interrupt(.cancel)
        let termination = try await running.value
        #expect(termination.pid == pid)
        #expect(await !repo.supervisor.isSupervised(pid: pid, planID: repo.planID, startTime: start))
        #expect(await repo.supervisor.all().isEmpty)
    }

    /// A grandchild that inherited restic's stdout keeps the pipe open after restic exits. The pid must
    /// stop being trusted when restic exits, not when the drains finish, or a process that reuses the
    /// pid in between could be taken for it.
    ///
    /// Driven by events, not wall-clock windows (Ruling R71): the script waits for `exit` before it
    /// exits and its grandchild holds stdout until `release`, so the pid is certainly supervised when
    /// the test reads it, and the drains certainly can't have finished when the removal is checked, however
    /// slowly a loaded machine schedules either side. The deadline only bounds a real failure.
    @Test func pidIsDroppedAtExitEvenWhileAChildHoldsStdoutOpen() async throws {
        let repo = try TempRepository()
        defer { repo.remove() }
        let exitFile = repo.root.appendingPathComponent("exit")
        let releaseFile = repo.root.appendingPathComponent("release")
        let exitsEarly = try script("""
            echo ready
            ( while [ ! -f '\(releaseFile.path)' ]; do /bin/sleep 0.02; done ) &
            while [ ! -f '\(exitFile.path)' ]; do /bin/sleep 0.02; done
            exit 0
            """, in: repo)
        let process = repo.process(try repo.invocation(.backup), executable: exitsEarly)

        let (ready, readyContinuation) = AsyncStream<Void>.makeStream()
        let finished = Atomic<Bool>(false)
        let running = Task {
            defer { finished.store(true, ordering: .sequentiallyConsistent) }
            return try await process.run { _ in readyContinuation.yield() }
        }
        // Always let the grandchild go, so a failing expectation can't leave the run waiting.
        defer { FileManager.default.createFile(atPath: releaseFile.path, contents: nil) }
        var readyIterator = ready.makeAsyncIterator()
        await readyIterator.next()
        let pid = try #require(await repo.supervisor.all().first, "restic can’t have exited yet, so it is supervised")

        FileManager.default.createFile(atPath: exitFile.path, contents: nil)
        let deadline = ContinuousClock.now + .seconds(30)
        while await !repo.supervisor.all().isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(await repo.supervisor.all().isEmpty, "pid \(pid) is still supervised after restic exited")
        let returnedEarly = finished.load(ordering: .sequentiallyConsistent)
        #expect(!returnedEarly, "run returned while the grandchild still held stdout, so the test proves nothing")

        FileManager.default.createFile(atPath: releaseFile.path, contents: nil)
        let termination = try await running.value
        #expect(termination.exitCode == 0)
    }

    @Test func aProcessRunsOnlyOnce() async throws {
        let repo = try TempRepository()
        defer { repo.remove() }
        let quick = try script("exit 0", in: repo)
        let process = repo.process(try repo.invocation(.unlock), executable: quick)
        _ = try await process.run { _ in }
        await #expect(throws: ResticProcessError.alreadyStarted) { try await process.run { _ in } }
    }

    @Test func trailingOutputIsNotLostWhenTheProcessExits() async throws {
        let repo = try TempRepository()
        defer { repo.remove() }
        // Writes a lot to both streams and exits at once; every line must still arrive.
        let chatty = try script(
            "/usr/bin/head -c 262144 /dev/zero | /usr/bin/tr '\\0' 'o'; echo\n"
                + "/usr/bin/head -c 262144 /dev/zero | /usr/bin/tr '\\0' 'e' >&2; echo >&2\n"
                + "i=0\nwhile [ $i -lt 5000 ]; do echo \"out $i\"; echo \"err $i\" >&2; i=$((i+1)); done\n"
                + "echo '{\"message_type\":\"exit_error\",\"code\":1,\"message\":\"last words\"}' >&2\nexit 1",
            in: repo)
        let run = try await repo.finish(
            repo.process(try repo.invocation(.check), executable: chatty), op: .check, log: MessageLog())
        #expect(run.messages.count == 10_003)
        #expect(run.termination.exitErrorMessage == "last words")
        #expect(run.termination.stderrTail.count == 20)
        #expect(run.termination.stderrTail.last?.contains("last words") == true)
    }

    /// Task 16d: an unchanged item's verbose line never reaches `onMessage`; every other verbose line does, read, and a
    /// malformed or cut one (the last line here has no newline and stops mid-field) is a verbose line with nothing in it,
    /// so it neither fails the run nor reaches the run log as text.
    @Test func unchangedVerboseLinesAreDroppedAndBrokenOnesTolerated() async throws {
        let repo = try TempRepository()
        defer { repo.remove() }
        let unchanged = #"{"message_type":"verbose_status","action":"unchanged","item":"/s/old","duration":0,"data_size":0,"data_size_in_repo":0,"metadata_size":0,"metadata_size_in_repo":0,"total_files":0}"#
        let added = #"{"message_type":"verbose_status","action":"new","item":"/s/new","duration":0.1,"data_size":5,"data_size_in_repo":90,"metadata_size":0,"metadata_size_in_repo":0,"total_files":0}"#
        let summary = #"{"message_type":"summary","files_new":1,"snapshot_id":"abc"}"#
        let fake = try script("""
            i=0; while [ $i -lt 2000 ]; do echo '\(unchanged)'; i=$((i+1)); done
            echo '\(added)'
            echo '{"message_type":"verbose_status","action":"new","item":"/s/x","data_size_in_repo":"lots"}'
            echo '\(summary)'
            printf '%s' '{"message_type":"verbose_status","action":"new","item":"/s/cut","duration":0.1,"data_si'
            """, in: repo)
        let run = try await repo.finish(
            repo.process(try repo.invocation(.backup), executable: fake), op: .backup, log: MessageLog())
        #expect(run.termination.exitCode == 0)
        #expect(run.termination.summary?.snapshotID == "abc")
        #expect(run.messages == [
            .verboseStatus(VerboseItem(action: "new", item: "/s/new", dataSizeInRepo: 90)),
            .verboseStatus(nil),
            .summary(BackupSummary(filesNew: 1, snapshotID: "abc")),
            .verboseStatus(nil),
        ])
    }

    /// restic 0.20.0 prints a line for every item a backup leaves out (`excluded_item`, `internal/ui/backup/json.go`,
    /// at verbosity 2): they say nothing the app keeps, and are dropped before decoding like unchanged items.
    @Test func excludedItemLinesAreDropped() async throws {
        let repo = try TempRepository()
        defer { repo.remove() }
        let fake = try script("""
            i=0; while [ $i -lt 2000 ]; do echo '{"message_type":"excluded_item","item":"/s/cache/'$i'"}'; i=$((i+1)); done
            echo '{"message_type":"summary","files_new":1,"snapshot_id":"abc"}'
            """, in: repo)
        let run = try await repo.finish(
            repo.process(try repo.invocation(.backup), executable: fake), op: .backup, log: MessageLog())
        #expect(run.messages == [.summary(BackupSummary(filesNew: 1, snapshotID: "abc"))])
    }

    /// Under the vendored restic: an excluded file's line is in the layout the drop expects, so none gets through.
    @Test func realResticsExcludedItemLinesAreDropped() async throws {
        let repo = try TempRepository()
        defer { repo.remove() }
        for name in ["keep.txt", "drop.tmp"] {
            try name.write(to: repo.source.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        try await repo.initialise()
        let run = try await repo.run(.backup) { inv in
            let at = inv.arguments.firstIndex(of: "--") ?? inv.arguments.endIndex
            inv.arguments.insert(contentsOf: ["--exclude", "*.tmp"], at: at)
        }
        #expect(run.termination.exitCode == 0, "\(run.termination.stderrTail)")
        #expect(run.messages.allSatisfy { if case .unknown = $0 { false } else { true } }, "\(run.messages)")
        #expect(run.termination.summary?.filesNew == 1)
    }

    /// A whole-volume failure can raise an error per file, millions of them: the stored list stops at
    /// `storedErrorLimit`, the rest are counted, and the unreadable count stays exact.
    @Test func aFloodOfItemErrorsIsCappedButCounted() async throws {
        let repo = try TempRepository()
        defer { repo.remove() }
        let fake = try script("""
            i=0; while [ $i -lt 50000 ]; do
              echo '{"message_type":"error","error":{"message":"open /f/'$i': permission denied"},"during":"archival","item":"/f/'$i'"}' >&2
              i=$((i+1))
            done
            exit 3
            """, in: repo)
        let run = try await repo.finish(
            repo.process(try repo.invocation(.backup), executable: fake), op: .backup, log: MessageLog())
        #expect(run.termination.messages.count == ResticProcess.storedErrorLimit)
        #expect(run.termination.droppedErrorCount == 40_000)
        #expect(run.termination.droppedArchivalErrorCount == 40_000)
        #expect(run.outcome == .warning(unreadable: 50_000))
    }

    @Test func aRunBelowTheLimitStoresEveryError() async throws {
        let repo = try TempRepository()
        defer { repo.remove() }
        let fake = try script("""
            for n in a b c; do
              echo '{"message_type":"error","error":{"message":"open /f/'$n': permission denied"},"during":"archival","item":"/f/'$n'"}' >&2
            done
            exit 3
            """, in: repo)
        let run = try await repo.finish(
            repo.process(try repo.invocation(.backup), executable: fake), op: .backup, log: MessageLog())
        #expect(run.termination.messages.count == 3)
        #expect(run.termination.droppedErrorCount == 0)
        #expect(run.outcome == .warning(unreadable: 3))
    }

    @Test func cancellingTheAwaitingTaskInterruptsAndWaitsForExit() async throws {
        let repo = try TempRepository()
        defer { repo.remove() }
        let slow = try script(
            Self.honoursInterrupt, in: repo, interpreter: "/usr/bin/perl")
        let process = repo.process(try repo.invocation(.backup), executable: slow)

        let (ready, readyContinuation) = AsyncStream<Void>.makeStream()
        let running = Task { try await process.run { _ in readyContinuation.yield() } }
        var readyIterator = ready.makeAsyncIterator()
        await readyIterator.next()
        let pids = await repo.supervisor.all()
        let pid = try #require(pids.first)

        running.cancel()
        let termination = try await running.value // must return, not crash
        #expect(termination.interruptIntent == .cancel)
        #expect(termination.exitCode == 130)
        #expect(kill(pid, 0) != 0, "the process should be gone")
        #expect(await repo.supervisor.all().isEmpty)
        let outcome = classify(
            operation: .backup, exitCode: termination.exitCode, interruptedByUs: termination.interruptIntent,
            terminatedBySignal: termination.terminatedBySignal, killedByUs: termination.killedByUs,
            summary: nil, errors: [], exitErrorMessage: nil)
        #expect(outcome == .cancelled)
    }

    @Test func anInterruptBeforeRunMeansResticNeverStarts() async throws {
        let repo = try TempRepository()
        defer { repo.remove() }
        let process = repo.process(try repo.invocation(.backup))
        await process.interrupt(.pause)

        let termination = try await process.run { _ in }
        // `neverStarted` and `pid == 0` are the proof; an elapsed-time bound added nothing a slow runner couldn't break.
        #expect(termination.neverStarted)
        #expect(termination.interruptIntent == .pause)
        #expect(termination.exitCode == 130)
        #expect(termination.pid == 0)
        #expect(await repo.supervisor.all().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: repo.repositoryDirectory.path))
    }

    /// A restore's summary is kept apart from a backup's (design of 8 Dec 2026).
    @Test func aRestoresSummaryIsKeptAsARestores() async throws {
        let repo = try TempRepository()
        defer { repo.remove() }
        let line = #"{"message_type":"summary","total_files":5,"files_restored":5,"total_bytes":500003,"bytes_restored":500003}"#
        let fake = try script("echo '\(line)'", in: repo)
        let process = ResticProcess(
            executable: fake, invocation: ResticInvocation(arguments: [], environment: [:]), planID: UUID(),
            supervisor: SupervisedProcesses(), homeDirectory: repo.root)
        let termination = try await process.run { _ in }
        #expect(termination.exitCode == 0)
        #expect(termination.summary == nil)
        #expect(termination.restoreSummary == RestoreSummary(
            totalFiles: 5, filesRestored: 5, filesSkipped: 0, totalBytes: 500_003, bytesRestored: 500_003))
    }
}
