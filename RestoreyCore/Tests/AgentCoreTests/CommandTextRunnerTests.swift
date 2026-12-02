import Foundation
import Testing
import TestSupport
@testable import AgentCore
@testable import RestoreyCore

/// Copy as restic Command in the agent (release design, "Copy as restic command"): `AgentState.resticCommand` renders the
/// plan's backup from the invocation a backup would get now, reading no secret and starting nothing. The copied text is
/// run here with `/bin/sh` and the vendored restic, so what a person pastes is what is checked.
@Suite(.runsRestic)
struct CommandTextRunnerTests {
    /// Runs `script` from a file in a clean `/bin/sh` whose home is the fixture's, so restic's default cache
    /// (`~/Library/Caches/restic`) is the fixture's too, never the real one.
    static func sh(_ script: String, home: URL) async throws -> Tool.Output {
        let file = home.deletingLastPathComponent().appendingPathComponent("copied-\(UUID().uuidString).sh")
        try Data(script.utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        return try await Tool.run("/usr/bin/env", ["-i", "HOME=\(home.path)", "PATH=/usr/bin:/bin", "/bin/sh", file.path])
    }

    static func error(_ work: () async throws -> Void) async -> AgentError? {
        do {
            try await work()
            return nil
        } catch {
            return error as? AgentError
        }
    }

    @Test func theCopiedCommandBacksUp() async throws {
        let f = try await RunnerFixture.make()
        defer { f.remove() }
        try f.write("a.txt", "one")
        let first = try await f.runner.runBackup(planID: f.planID, trigger: .scheduled)
        guard case .success = first.outcome else {
            Issue.record("expected success, got \(first.outcome)")
            return
        }
        // Changed, so `--skip-if-unchanged` makes a snapshot.
        try f.write("b.txt", "two")

        let text = try await f.state.resticCommand(f.planID).text
        #expect(text.split(separator: "\n").last?.hasPrefix("'\(f.restic.path)' backup ") == true)
        #expect(!text.contains(f.cache.path), "restic’s own cache, not Restorey’s")
        #expect(!text.contains(RunnerFixture.password))
        let script = text.replacing("'<repository password>'", with: "'\(RunnerFixture.password)'")
        #expect(script != text)

        let output = try await Self.sh(script, home: f.home)
        #expect(output.status == 0, "\(output.text)")
        let snapshots = try await f.snapshots()
        #expect(snapshots.count == 2)
        #expect(Set(snapshots.map(\.hostname)) == ["fixturehost"])
    }

    @Test func aConfigErrorRefusesIt() async throws {
        let f = try await RunnerFixture.make(createRepository: false)
        defer { f.remove() }
        // A newer Restorey wrote config.json.
        let newer = #"{"schemaVersion": 99, "payload": {"plans": [], "somethingNew": true}}"#
        try Data(newer.utf8).write(to: f.support.appendingPathComponent("config.json"))
        let (state, _) = await f.reloaded()

        let history = await Self.error { _ = try await state.history(f.planID) }
        let command = await Self.error { _ = try await state.resticCommand(f.planID) }
        #expect(history == .configUnavailable)
        #expect(command == history)
    }

    @Test func anUnknownPlanRefusesIt() async throws {
        let f = try await RunnerFixture.make(createRepository: false)
        defer { f.remove() }
        let other = UUID()

        let history = await Self.error { _ = try await f.state.history(other) }
        let command = await Self.error { _ = try await f.state.resticCommand(other) }
        #expect(history == .unknownPlan)
        #expect(command == history)
    }

    @Test func itWritesNoRunRecordAndStartsNothing() async throws {
        let f = try await RunnerFixture.make()
        defer { f.remove() }
        let historyBefore = await f.history()
        // Each status has the next sequence number; nothing else may differ.
        var statusBefore = await f.state.status()
        statusBefore.sequence = nil
        let logsBefore = try FileManager.default.subpathsOfDirectory(atPath: f.logs.path)
        let infoBefore = f.agentInfo.value

        _ = try await f.state.resticCommand(f.planID)

        #expect(await f.history() == historyBefore)
        var statusAfter = await f.state.status()
        statusAfter.sequence = nil
        #expect(statusAfter == statusBefore)
        #expect(try FileManager.default.subpathsOfDirectory(atPath: f.logs.path) == logsBefore)
        #expect(await f.dependencies.queues.pendingKeyCount == 0)
        #expect(await f.runner.networkedCommands.isEmpty)
        #expect(f.agentInfo.value == infoBefore)
        #expect(f.agentLog.value.isEmpty)
    }

    /// No Keychain read, for any kind of plan: the text names the secrets, never their values. A raw plan with its own
    /// variable, whose value a backup would read.
    @Test func itReadsNoSecret() async throws {
        let f = try await RunnerFixture.make(createRepository: false) {
            guard case .raw(let repository, _) = $0.repository else { return }
            $0.repository = .raw(repository: repository, environmentNames: ["RESTOREY_TEST_VALUE"])
        }
        defer { f.remove() }
        try f.secrets.write("not-to-be-read", for: .environment(f.planID, name: "RESTOREY_TEST_VALUE"))
        let before = f.secretReads

        let text = try await f.state.resticCommand(f.planID).text

        #expect(f.secretReads == before)
        #expect(text.contains("export RESTOREY_TEST_VALUE='<value of RESTOREY_TEST_VALUE>'"))
        #expect(!text.contains("not-to-be-read"))
    }

    /// A folder whose name holds a control character (U+0015 is bash's "discard line"): the call is refused with the
    /// sentence the app shows, the name shown with U+FFFD in place of each such character. Like a copy that succeeds,
    /// it reads no secret and records nothing.
    @Test func aFolderWithAControlCharacterRefusesItWithASentence() async throws {
        let f = try await RunnerFixture.make(createRepository: false) {
            guard case .raw(let repository, _) = $0.repository else { return }
            $0.repository = .raw(repository: repository, environmentNames: ["RESTOREY_TEST_VALUE"])
            $0.sources.append($0.sources[0] + "/x\u{15}touch injected\n")
        }
        defer { f.remove() }
        try f.secrets.write("not-to-be-read", for: .environment(f.planID, name: "RESTOREY_TEST_VALUE"))
        let folder = f.source.path + "/x\u{15}touch injected\n"
        let reads = f.secretReads
        let historyBefore = await f.history()
        let logsBefore = try FileManager.default.subpathsOfDirectory(atPath: f.logs.path)

        let error = await Self.error { _ = try await f.state.resticCommand(f.planID) }

        let shown = PasteSafety.shown(folder)
        #expect(error == .commandNotCopyable(ResticCommandRefusal(item: .folder, value: folder)))
        #expect(error?.message == "Restorey can’t copy this plan’s command: the folder “\(shown)” has a character in its "
            + "name that a terminal would read as a keystroke. Rename the folder, or run the backup from Restorey.")
        #expect(PasteSafety.unsafeScalar(in: error?.message ?? "\u{15}") == nil)
        #expect(f.secretReads == reads)
        #expect(await f.history() == historyBefore)
        #expect(try FileManager.default.subpathsOfDirectory(atPath: f.logs.path) == logsBefore)
        #expect(f.speedTest.calls.value == 0)
    }

    /// A networked plan's command has the upload limit a backup starting now would get (half of the measured upload
    /// here), and getting it runs no speed test. Nothing reaches the repository: restic isn't run.
    @Test func aNetworkedPlansCommandHasTheLimitAndRunsNoSpeedTest() async throws {
        let settings = NetworkSettings(uploadLimit: .percent(50), skipOnConstrainedNetwork: true, skippedWiFiNames: [])
        let f = try await RunnerFixture.make(createRepository: false, networkSettings: settings) {
            $0.repository = .raw(repository: "rest:http://127.0.0.1:9/one", environmentNames: [])
        }
        defer { f.remove() }
        let measured = UploadSpeedRecord(latest: UploadSpeedMeasurement(
            bitsPerSecond: 320_000_000, bytesSent: 1, measuredAt: f.clock.now.addingTimeInterval(-3600)))
        try await AgentState.uploadSpeedsStore(in: f.support).save(UploadSpeedsFile(records: [.ethernet: measured]))

        // A Wi-Fi network with no measurement: a backup would test it first; the command doesn't.
        f.network.set(.satisfied(constrained: false, expensive: false, interface: .wiFi))
        f.wiFiName.set("Office")
        let unmeasured = try await f.state.resticCommand(f.planID).text
        #expect(!unmeasured.contains("--limit-upload"))
        #expect(f.speedTest.calls.value == 0)

        f.network.set(.satisfied(constrained: false, expensive: false, interface: .wired))
        let limited = try await f.state.resticCommand(f.planID).text
        // 50% of 320 Mbit/s is 19,531 KiB/s.
        #expect(limited.contains(" --limit-upload 19531 "))
        #expect(f.speedTest.calls.value == 0)
    }
}
