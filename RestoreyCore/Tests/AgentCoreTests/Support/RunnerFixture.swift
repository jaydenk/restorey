import Foundation
import Synchronization
import Testing
@testable import AgentCore
import RestoreyCore
import TestSupport

/// The vendored restic. A missing binary is a failure, never a skip: a skipped test would hide a broken fetch.
enum ResticBinary {
    struct Missing: Error, CustomStringConvertible {
        let path: String
        var description: String { "restic not found at \(path). Run scripts/fetch-binaries.sh or set RESTIC_BINARY." }
    }

    /// Also throws unless the test holds a restic slot (`.runsRestic`), so no test runs restic outside the limit.
    static func require() throws -> URL {
        try ResticSlots.requireHeld()
        let url: URL
        if let path = ProcessInfo.processInfo.environment["RESTIC_BINARY"], !path.isEmpty {
            url = URL(fileURLWithPath: path)
        } else {
            // <repo>/RestoreyCore/Tests/AgentCoreTests/Support/RunnerFixture.swift -> <repo>/vendor/restic
            url = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("vendor/restic")
        }
        guard FileManager.default.isExecutableFile(atPath: url.path) else { throw Missing(path: url.path) }
        return url
    }
}

/// The fixture's store as the agent sees it: each read is counted, so a test can show a call reads no secret.
final class CountingSecretStore: SecretStore {
    let inner: InMemorySecretStore
    let reads = Locked(0)
    /// Accounts whose reads and writes fail as a locked Keychain's would.
    private let failing = Locked<Set<String>>([])
    init(_ inner: InMemorySecretStore) { self.inner = inner }
    func failReads(of account: String) { failing.mutate { $0.insert(account) } }
    private func check(_ key: SecretKey) throws {
        if failing.value.contains(key.account) {
            throw SecretStoreError.keychain(status: -25308, message: "User interaction is not allowed.")
        }
    }
    func read(_ key: SecretKey) throws -> String? {
        reads.mutate { $0 += 1 }
        try check(key)
        return try inner.read(key)
    }
    func write(_ value: String, for key: SecretKey) throws {
        try check(key)
        try inner.write(value, for: key)
    }
    func delete(_ key: SecretKey) throws { try inner.delete(key) }
    func deleteAll(planID: UUID) throws { try inner.deleteAll(planID: planID) }
}

/// A value shared with the runner's injected closures. A class, so escaping closures can capture it.
final class Locked<Value: Sendable>: Sendable {
    private let storage: Mutex<Value>
    init(_ value: Value) { storage = Mutex(value) }
    var value: Value { storage.withLock { $0 } }
    func set(_ value: Value) { storage.withLock { $0 = value } }
    /// Sets `value` and returns what it was.
    func exchange(_ value: Value) -> Value { storage.withLock { let old = $0; $0 = value; return old } }
    func mutate(_ change: (inout Value) -> Void) { storage.withLock { change(&$0) } }
}

final class FixtureClock: Sendable {
    private let value = Mutex(Date(timeIntervalSince1970: 1_800_000_000))
    var now: Date { value.withLock { $0 } }
    func advance(_ seconds: TimeInterval) { value.withLock { $0 += seconds } }
}

/// Records every ping, in order, optionally taking `delay` over each like a slow check-in service.
actor RecordingCheckIn: CheckInSending {
    private(set) var pings: [CheckInPing] = []
    /// The same pings, by plan.
    private(set) var pingsByPlan: [UUID: [CheckInPing]] = [:]
    private let delay: Duration
    init(delay: Duration = .zero) { self.delay = delay }
    func send(_ ping: CheckInPing, planID: UUID) async {
        if delay > .zero { try? await Task.sleep(for: delay) }
        pings.append(ping)
        pingsByPlan[planID, default: []].append(ping)
    }
}

/// One snapshot as `restic snapshots --json` lists it.
struct ListedSnapshot: Decodable, Equatable {
    let id: String
    let hostname: String
    let paths: [String]
    let tags: [String]?
}

/// A scratch world for the runner: a source folder, a local repository, cache, home, logs and the
/// agent's support directory as siblings (so nothing restic writes lands in the source), a real
/// `AgentState`, and a `PlanRunner` wired to fakes for the probe, the environment and the check-in.
///
/// The helper script stands in for the agent executable: restic runs it as `RESTIC_PASSWORD_COMMAND`
/// and it prints the contents of `passwordFile`, so a test can make the password wrong.
final class RunnerFixture: Sendable {
    static let password = "fixture-password-not-a-secret"

    let root: URL
    let source: URL
    let repository: URL
    let cache: URL
    let home: URL
    let logs: URL
    let support: URL
    let passwordFile: URL
    let helper: URL
    let restic: URL
    let clock: FixtureClock
    let secrets: InMemorySecretStore
    /// How many times the state and the runner have read `secrets`.
    var secretReads: Int { countingSecrets.reads.value }
    let countingSecrets: CountingSecretStore
    let checkIn: RecordingCheckIn
    let fda: Locked<FDAProbeResult>
    let power: Locked<PowerState>
    /// The network path the preflight sees; unconstrained by default.
    let network: Locked<NetworkState>
    /// The Wi-Fi name the runner reads (nil: unreadable), and how many times it has read it.
    let wiFiName: Locked<String?>
    let wiFiNameReads: Locked<Int>
    /// The stand-in for `networkQuality` behind `speedTester`, which keeps `upload-speeds.json` in `support`.
    let speedTest: FakeSpeedTest
    let speedTester: SpeedTester
    let supervisor: SupervisedProcesses
    let state: AgentState
    let runner: PlanRunner
    let dependencies: RunnerDependencies
    /// Lines the runner wrote to the agent log at ERROR.
    let agentLog: Locked<[String]>
    /// Lines the runner wrote to the agent log at INFO.
    let agentInfo: Locked<[String]>
    /// "create" and "release" for each idle-sleep assertion the runner's `SleepPrevention` took.
    let sleepAssertions: Locked<[String]>
    let sleepPrevention: SleepPrevention
    /// What the runner's `binaryReplaced` returns.
    let binaryReplaced: Locked<Bool>
    let planID: UUID

    private init(
        root: URL, restic: URL, clock: FixtureClock, secrets: InMemorySecretStore, countingSecrets: CountingSecretStore,
        checkIn: RecordingCheckIn,
        fda: Locked<FDAProbeResult>, power: Locked<PowerState>, network: Locked<NetworkState>,
        wiFiName: Locked<String?>, wiFiNameReads: Locked<Int>, speedTest: FakeSpeedTest, speedTester: SpeedTester,
        supervisor: SupervisedProcesses, state: AgentState, runner: PlanRunner, dependencies: RunnerDependencies, agentLog: Locked<[String]>,
        agentInfo: Locked<[String]>,
        sleepAssertions: Locked<[String]>, sleepPrevention: SleepPrevention, binaryReplaced: Locked<Bool>,
        planID: UUID
    ) {
        self.root = root
        source = root.appendingPathComponent("source")
        repository = root.appendingPathComponent("repo")
        cache = root.appendingPathComponent("cache")
        home = root.appendingPathComponent("home")
        logs = root.appendingPathComponent("logs")
        support = root.appendingPathComponent("support")
        passwordFile = root.appendingPathComponent("password")
        helper = root.appendingPathComponent("helper.sh")
        self.restic = restic
        self.clock = clock
        self.secrets = secrets
        self.countingSecrets = countingSecrets
        self.checkIn = checkIn
        self.fda = fda
        self.power = power
        self.network = network
        self.wiFiName = wiFiName
        self.wiFiNameReads = wiFiNameReads
        self.speedTest = speedTest
        self.speedTester = speedTester
        self.supervisor = supervisor
        self.state = state
        self.runner = runner
        self.dependencies = dependencies
        self.agentLog = agentLog
        self.agentInfo = agentInfo
        self.sleepAssertions = sleepAssertions
        self.sleepPrevention = sleepPrevention
        self.binaryReplaced = binaryReplaced
        self.planID = planID
    }

    /// The default for `cloudOnlyDeadline` and `preflightDeadline`: no test that isn't about a deadline can reach it,
    /// however slow the runner. A test whose subject is the deadline passes a tiny one and holds the work past it.
    static let unreachableDeadline: TimeInterval = 3600

    /// - Parameters:
    ///   - executable: restic, or a stand-in script; defaults to the vendored restic.
    ///   - createRepository: runs `createRepository` (restic init) before returning.
    ///   - confirmKit: confirms the recovery kit, which every scheduled backup requires.
    ///   - stableAncestors: keeps the files in /Users/Shared rather than the shared temporary folder,
    ///     whose metadata other tests (and other processes) keep changing (see `PlanRunnerTests.Unchanged`).
    ///   - networkSettings: the Mac-wide network settings in `config.json` when the agent loads it.
    static func make(
        origin: RepositoryOrigin = .created,
        executable: URL? = nil,
        createRepository: Bool = true,
        confirmKit: Bool = true,
        gracePeriod: Duration = .seconds(10),
        stableAncestors: Bool = false,
        pingDelay: Duration = .zero,
        networkSettings: NetworkSettings = .defaults,
        retryLock: String = "5m",
        change: (inout Plan) -> Void = { _ in },
        cloudOnlySkipped: @escaping @Sendable ([String], [String]) -> CloudOnlyCounter.Result? = { _, _ in nil },
        cloudOnlyDeadline: TimeInterval = RunnerFixture.unreachableDeadline,
        /// Nil: the runner's default, `<support>/not-for-backup`.
        notForBackupDirectory: URL? = nil,
        linkResolver: LinkResolver = .live,
        otherFileSystems: @escaping @Sendable ([String]) -> [String] = { _ in [] },
        fileExists: @escaping @Sendable (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
        preflightDeadline: TimeInterval = RunnerFixture.unreachableDeadline,
        listingsThresholds: ListingsGrowth.Thresholds = .standard
    ) async throws -> RunnerFixture {
        let fm = FileManager.default
        let base = stableAncestors ? URL(fileURLWithPath: "/Users/Shared", isDirectory: true) : fm.temporaryDirectory
        let root = base.appendingPathComponent("restorey-runner-\(UUID().uuidString)", isDirectory: true)
        do {
            return try await make(
                root: root, origin: origin, executable: executable, createRepository: createRepository,
                confirmKit: confirmKit, gracePeriod: gracePeriod, pingDelay: pingDelay,
                networkSettings: networkSettings, retryLock: retryLock, cloudOnlySkipped: cloudOnlySkipped,
                cloudOnlyDeadline: cloudOnlyDeadline, notForBackupDirectory: notForBackupDirectory,
                linkResolver: linkResolver,
                otherFileSystems: otherFileSystems, fileExists: fileExists, preflightDeadline: preflightDeadline,
                listingsThresholds: listingsThresholds, change: change)
        } catch {
            // The caller's `defer { remove() }` isn't in place yet.
            try? fm.removeItem(at: root)
            throw error
        }
    }

    private static func make(
        root: URL, origin: RepositoryOrigin, executable: URL?, createRepository: Bool, confirmKit: Bool,
        gracePeriod: Duration, pingDelay: Duration, networkSettings: NetworkSettings, retryLock: String,
        cloudOnlySkipped: @escaping @Sendable ([String], [String]) -> CloudOnlyCounter.Result?,
        cloudOnlyDeadline: TimeInterval,
        notForBackupDirectory: URL?,
        linkResolver: LinkResolver,
        otherFileSystems: @escaping @Sendable ([String]) -> [String],
        fileExists: @escaping @Sendable (String) -> Bool, preflightDeadline: TimeInterval,
        listingsThresholds: ListingsGrowth.Thresholds,
        change: (inout Plan) -> Void
    ) async throws -> RunnerFixture {
        let fm = FileManager.default
        for name in ["source", "cache", "home", "logs", "support"] {
            try fm.createDirectory(
                at: root.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        try password.write(to: root.appendingPathComponent("password"), atomically: true, encoding: .utf8)
        let helper = root.appendingPathComponent("helper.sh")
        try "#!/bin/sh\ncat '\(root.appendingPathComponent("password").path)'\n"
            .write(to: helper, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)
        let restic = try ResticBinary.require()

        let clock = FixtureClock()
        let secrets = InMemorySecretStore()
        let countingSecrets = CountingSecretStore(secrets)
        let checkIn = RecordingCheckIn(delay: pingDelay)
        let agentLog = Locked<[String]>([])
        let agentInfo = Locked<[String]>([])
        let fda = Locked<FDAProbeResult>(.granted)
        let power = Locked(PowerState(onBattery: false, percent: 100))
        let network = Locked(NetworkState.satisfied(constrained: false, expensive: false))
        let wiFiName = Locked<String?>(nil)
        let wiFiNameReads = Locked(0)
        let supervisor = SupervisedProcesses()
        let sleepAssertions = Locked<[String]>([])
        let binaryReplaced = Locked(false)
        let sleepPrevention = SleepPrevention(api: SleepPrevention.AssertionAPI(
            create: { _ in sleepAssertions.mutate { $0.append("create") }; return 1 },
            release: { _ in sleepAssertions.mutate { $0.append("release") } }))
        let support = root.appendingPathComponent("support")
        try await AgentState.configStore(in: support).save(ConfigFile(plans: [], network: networkSettings))
        let logStore = RunLogStore(root: root.appendingPathComponent("logs"), subsystem: "test.restorey")
        let state = await AgentState(directory: support, secrets: countingSecrets, runLogs: logStore, now: { clock.now })
        let speedTest = FakeSpeedTest(now: { clock.now })
        let speedTester = SpeedTester(
            store: AgentState.uploadSpeedsStore(in: support), run: { await speedTest.run() }, now: { clock.now },
            log: { line in agentInfo.mutate { $0.append(line) } })

        var plan = Plan.newHotPlan(
            name: "Fixture",
            repository: .raw(repository: root.appendingPathComponent("repo").path, environmentNames: []),
            origin: origin, hostLabel: "fixturehost",
            sources: [root.appendingPathComponent("source").path], exclusions: [], now: clock.now)
        change(&plan)
        _ = try await state.savePlan(SavePlanRequest(
            plan: plan, secrets: [SecretEntry(key: .repositoryPassword(plan.id), value: password)]))

        let dependencies = RunnerDependencies(
            state: state, secrets: countingSecrets, queues: RepositoryQueues(), supervisor: supervisor,
            logStore: logStore,
            checkIn: checkIn,
            resticExecutable: executable ?? restic, helperExecutable: helper,
            cacheDirectory: root.appendingPathComponent("cache"), credentialsDirectory: support,
            homeDirectory: root.appendingPathComponent("home"), logSubsystem: "test.restorey",
            fdaProbe: { fda.value },
            preflightEnvironment: {
                PreflightEnvironment(
                    power: power.value, network: network.value,
                    isMountPoint: { _ in false },
                    fileExists: fileExists,
                    currentWiFiName: {
                        wiFiNameReads.mutate { $0 += 1 }
                        return wiFiName.value
                    })
            },
            preflightDeadline: preflightDeadline,
            now: { clock.now },
            interruptGracePeriod: gracePeriod,
            sleepPrevention: sleepPrevention,
            agentLog: { line in agentLog.mutate { $0.append(line) } },
            agentInfo: { line in agentInfo.mutate { $0.append(line) } },
            binaryReplaced: { binaryReplaced.value },
            cloudOnlySkipped: cloudOnlySkipped, cloudOnlyDeadline: cloudOnlyDeadline,
            notForBackupDirectory: notForBackupDirectory,
            maintenanceRetryLock: retryLock, linkResolver: linkResolver, otherFileSystems: otherFileSystems,
            speedTester: speedTester, listingsThresholds: listingsThresholds, filesReadGate: FilesReadGate())
        let runner = PlanRunner(dependencies: dependencies)
        await runner.recoverAfterStart()
        // The launch's cache measurement pushes a status of its own: waited for here, so a test counting pushes starts
        // from a quiet agent rather than racing it.
        await runner.cacheSizeMeasured()
        await state.attach(runner: runner)

        let fixture = RunnerFixture(
            root: root, restic: restic, clock: clock, secrets: secrets, countingSecrets: countingSecrets,
            checkIn: checkIn, fda: fda,
            power: power, network: network, wiFiName: wiFiName, wiFiNameReads: wiFiNameReads, speedTest: speedTest,
            speedTester: speedTester, supervisor: supervisor, state: state, runner: runner, dependencies: dependencies,
            agentLog: agentLog, agentInfo: agentInfo, sleepAssertions: sleepAssertions, sleepPrevention: sleepPrevention,
            binaryReplaced: binaryReplaced, planID: plan.id)
        if createRepository { _ = try await runner.createRepository(planID: plan.id) }
        if confirmKit { _ = try await state.confirmRecoveryKit(plan.id) }
        return fixture
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: State

    func plan() async -> Plan {
        await state.status().plans.first { $0.plan.id == planID }!.plan
    }

    func history() async -> PlanRunHistory {
        try! await state.runInputs(planID).history
    }

    /// Marks a backup of the plan as in progress, as an agent that died mid-run leaves it: the next agent's recovery
    /// records it interrupted and unlocks its repository (the only repositories recovery unlocks).
    @discardableResult
    func markBackupInProgress() async throws -> RunRecord {
        let record = RunRecord(
            id: UUID(), planID: planID, operation: .backup, trigger: .scheduled, startedAt: clock.now,
            endedAt: clock.now, outcome: .interrupted, summary: nil, logFile: "")
        try await state.updateHistory(planID) {
            $0.runningRecord = record
            $0.runningRecordID = record.id
        }
        return record
    }

    /// A second agent (state and runner) reading the same files, as after a restart.
    func reloaded() async -> (AgentState, PlanRunner) {
        let clock = clock
        let state = await AgentState(directory: support, secrets: secrets, now: { clock.now })
        var dependencies = dependencies
        dependencies.state = state
        let runner = PlanRunner(dependencies: dependencies)
        await state.attach(runner: runner)
        return (state, runner)
    }

    /// The agent starting again as `main.swift` wires it: the runner exists, but the state gets it only once
    /// `recoverAfterStart()` has returned, so the caller attaches it.
    func reloadedUnattached() async -> (AgentState, PlanRunner) {
        let clock = clock
        let state = await AgentState(directory: support, secrets: secrets, now: { clock.now })
        var dependencies = dependencies
        dependencies.state = state
        return (state, PlanRunner(dependencies: dependencies))
    }

    func status() async -> PlanStatus {
        await state.status().plans.first { $0.plan.id == planID }!
    }

    /// Every ping sent so far, once the runner has handed over all it queued.
    func pings() async -> [CheckInPing] {
        await runner.pingsFlushed()
        return await checkIn.pings
    }

    /// Changes the plan through `savePlan`, keeping the recovery kit (same repository and password).
    func updatePlan(_ change: (inout Plan) -> Void) async throws {
        var plan = await plan()
        change(&plan)
        _ = try await state.savePlan(SavePlanRequest(
            plan: plan, secrets: [SecretEntry(key: .repositoryPassword(plan.id), value: Self.password)]))
    }

    /// Adds a second plan, recovery kit confirmed, backing up the same source to the same repository.
    func addPlanOnTheSameRepository(name: String) async throws -> UUID {
        let plan = Plan.newHotPlan(
            name: name, repository: .raw(repository: repository.path, environmentNames: []),
            origin: .adopted, hostLabel: "fixturehost", sources: [source.path], exclusions: [], now: clock.now)
        _ = try await state.savePlan(SavePlanRequest(
            plan: plan, secrets: [SecretEntry(key: .repositoryPassword(plan.id), value: Self.password)]))
        _ = try await state.confirmRecoveryKit(plan.id)
        return plan.id
    }

    /// Adds a plan, recovery kit confirmed, backing up the fixture's source to `repository` (a path, or a location on
    /// another machine that restic is never actually pointed at).
    func addPlan(_ name: String, repository: String, limit: Int? = nil) async throws -> UUID {
        var plan = Plan.newHotPlan(
            name: name, repository: .raw(repository: repository, environmentNames: []), origin: .created,
            hostLabel: "fixturehost", sources: [source.path], exclusions: [], now: clock.now)
        plan.uploadLimitKiB = limit
        _ = try await state.savePlan(SavePlanRequest(
            plan: plan, secrets: [SecretEntry(key: .repositoryPassword(plan.id), value: Self.password)]))
        _ = try await state.confirmRecoveryKit(plan.id)
        return plan.id
    }

    /// Operations of `recent`, oldest first, which reads more naturally in assertions.
    func operations() async -> [ResticOperation] {
        await history().recent.reversed().map(\.operation)
    }

    // MARK: Source data

    func write(_ name: String, _ contents: String) throws {
        try contents.write(to: source.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    /// `count` files of `megabytes` each, of random (incompressible) data, off the cooperative pool.
    func writeRandomFiles(count: Int, megabytes: Int) async throws {
        try await Tool.writeRandomFiles(count: count, megabytes: megabytes, in: source)
    }

    // MARK: restic, run directly (outside the runner)

    func context() -> ResticContext {
        ResticContext(
            cacheDirectory: cache, helperExecutable: helper, credentialsFile: nil, rawEnvironment: [:],
            homeDirectory: home)
    }

    /// Runs `op` for `plan` (default: the fixture's plan) straight through `ResticProcess`.
    func restic(
        _ op: ResticOperation, plan: Plan? = nil, transform: (inout ResticInvocation) -> Void = { _ in }
    ) async throws -> ResticTermination {
        try await restic(op, plan: plan, rawLines: nil, transform: transform)
    }

    /// `restic`, with every line of standard output handed over undecoded instead of parsed.
    func restic(
        _ op: ResticOperation, plan: Plan? = nil, rawLines raw: (@Sendable (ArraySlice<UInt8>) -> Void)?,
        transform: (inout ResticInvocation) -> Void
    ) async throws -> ResticTermination {
        let target: Plan
        if let plan { target = plan } else { target = await self.plan() }
        var invocation = makeInvocation(op, plan: target, context: context())
        transform(&invocation)
        return try await ResticProcess(
            executable: restic, invocation: invocation, planID: target.id, supervisor: SupervisedProcesses(),
            homeDirectory: home, rawStandardOutput: raw
        ).run { _ in }
    }

    /// Every snapshot in the repository, of every host.
    func snapshots() async throws -> [ListedSnapshot] {
        let collected = Locked<[String]>([])
        let target = await plan()
        let invocation = makeInvocation(.snapshots(allHosts: true), plan: target, context: context())
        let termination = try await ResticProcess(
            executable: restic, invocation: invocation, planID: target.id, supervisor: SupervisedProcesses(),
            homeDirectory: home
        ).run { message in
            if case .unparseable(let line) = message, line.hasPrefix("[") { collected.mutate { $0.append(line) } }
        }
        #expect(termination.exitCode == 0, "snapshots: \(termination.stderrTail)")
        guard let line = collected.value.last else { return [] }
        return try JSONDecoder().decode([ListedSnapshot].self, from: Data(line.utf8))
    }

    /// Entries in the repository's `locks/` directory.
    func lockFiles() -> [String] {
        let dir = repository.appendingPathComponent("locks")
        return ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
    }

    /// Polls the plan's status until `predicate` holds.
    func waitForPhase(
        timeout: Duration = .seconds(60), _ predicate: (PlanPhase) -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if predicate(await status().phase) { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("timed out waiting for the plan’s phase; it is \(await status().phase)")
    }

    /// Writes an executable shell script in the fixture's root.
    func script(_ name: String, _ body: String) throws -> URL {
        let url = root.appendingPathComponent(name)
        try ("#!/bin/sh\n" + body).write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }
}

extension PlanPhase {
    var isRunning: Bool { if case .running = self { true } else { false } }
    var progress: BackupStatus? { if case .running(let progress, _) = self { progress } else { nil } }
    var retrying: String? { if case .running(_, let retrying) = self { retrying } else { nil } }
}
