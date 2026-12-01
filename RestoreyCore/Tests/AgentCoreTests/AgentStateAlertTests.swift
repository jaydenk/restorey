import Foundation
import Testing
import TestSupport
@testable import AgentCore
import RestoreyCore

/// The agent's alert bookkeeping end to end: conditions raised in history are posted through the
/// notifier on the back-off schedule, and the notification state is saved in `state.json`.
struct AgentStateAlertTests {
    private typealias TempDirectory = AgentStateTests.TempDirectory
    private typealias TestClock = AgentStateTests.TestClock

    private struct World {
        let dir: TempDirectory
        let clock: TestClock
        let state: AgentState
        let plan: Plan
        let notifier: FakeNotifier
    }

    /// Calls that don't return until `answer()`, like a notification centre that has stopped answering.
    /// A post that was hanging fails when answered: its caller gave up on it long ago.
    actor HangingNotifier: AlertNotifying {
        struct Abandoned: Error {}
        private var hangAuthorisation: Bool
        private var hangPosts: Bool
        private var waiting: [CheckedContinuation<Void, Never>] = []
        private(set) var posted: [AlertContent] = []
        private(set) var authorisationCalls = 0
        private(set) var postCalls = 0
        /// What an authorisation call that does answer says.
        var authorised: Bool? = true

        init(hangAuthorisation: Bool, hangPosts: Bool) {
            self.hangAuthorisation = hangAuthorisation
            self.hangPosts = hangPosts
        }

        func authorisationStatus() async -> Bool? {
            authorisationCalls += 1
            if hangAuthorisation { await withCheckedContinuation { waiting.append($0) } }
            return authorised
        }

        func hangAuthorisationFromNow() { hangAuthorisation = true }
        func set(authorised: Bool?) { self.authorised = authorised }

        func post(_ alert: AlertContent) async throws {
            postCalls += 1
            if hangPosts {
                await withCheckedContinuation { waiting.append($0) }
                throw Abandoned()
            }
            posted.append(alert)
        }

        func remove(identifiers: [String]) async {}

        var hangingCalls: Int { waiting.count }

        /// Lets only the oldest suspended call return, as an abandoned call answering late would.
        func resumeOldest() {
            guard !waiting.isEmpty else { return }
            waiting.removeFirst().resume()
        }

        func answer() {
            hangAuthorisation = false
            hangPosts = false
            waiting.forEach { $0.resume() }
            waiting.removeAll()
        }
    }

    private func world(
        authorised: Bool? = true, stateStore: AgentStateTests.ControlledStore<RunState>? = nil
    ) async throws -> World {
        let dir = try TempDirectory()
        let clock = TestClock()
        let state: AgentState
        if let stateStore {
            state = await AgentState(
                configStore: AgentState.configStore(in: dir.url), stateStore: stateStore,
                secrets: InMemorySecretStore(), credentialsDirectory: dir.url, now: clock.function)
        } else {
            state = await AgentState(directory: dir.url, secrets: InMemorySecretStore(), now: clock.function)
        }
        let plan = try await addPlan("Home", to: state, clock: clock)
        return World(dir: dir, clock: clock, state: state, plan: plan, notifier: FakeNotifier(authorised: authorised))
    }

    private func addPlan(
        _ name: String, to state: AgentState, clock: TestClock, checkInURL: String? = nil
    ) async throws -> Plan {
        var plan = Plan.newHotPlan(
            name: name, repository: .raw(repository: "/Volumes/Backup/restic", environmentNames: []),
            origin: .created, hostLabel: "mac", sources: ["/Users/me/Documents"], exclusions: [], now: clock.now)
        plan.hasCheckInURL = checkInURL != nil
        _ = try await state.savePlan(SavePlanRequest(
            plan: plan,
            secrets: [SecretEntry(key: .repositoryPassword(plan.id), value: "pw")]
                + (checkInURL.map { [SecretEntry(key: .checkInURL(plan.id), value: $0)] } ?? [])))
        // A recent success, so `noRecentSuccess` stays out of the way.
        try await state.updateHistory(plan.id) { $0.lastSuccessAt = clock.now }
        return plan
    }

    private func recordBackup(_ outcome: RunOutcome, in world: World) async throws {
        let now = world.clock.now
        let planID = world.plan.id
        try await world.state.updateHistory(planID) { history in
            history.record(RunRecord(
                id: UUID(), planID: planID, operation: .backup, trigger: .scheduled, startedAt: now, endedAt: now,
                outcome: outcome, summary: nil, logFile: ""))
            if case .success = outcome { history.lastSuccessAt = now }
        }
    }

    /// The alerts saved in `state.json`, read back from disk.
    private func savedAlerts(_ world: World, plan: UUID? = nil) async throws -> [AlertCondition: AlertNotificationState] {
        let stored = try await AgentState.stateStore(in: world.dir.url).load()
        return stored?.plans[plan ?? world.plan.id]?.activeAlerts ?? [:]
    }

    // MARK: hello (Ruling R68)

    private func hello(_ state: AgentState) async -> HelloReply {
        await state.helloReply(agentVersion: "1", agentBuild: "2", executablePath: "/x", executableFingerprint: nil)
    }

    /// R76: hello names the same agent run as the statuses, so the app can retire the run before a relaunch.
    @Test func helloNamesTheRunItsStatusesCarry() async throws {
        let world = try await world()
        let reply = await hello(world.state)
        let status = await world.state.status()
        #expect(reply.agentRun != nil)
        #expect(reply.agentRun == status.agentRun)
    }

    /// The notification centre has stopped answering: `hello` still replies at once, from what it knows.
    @Test func helloRepliesPromptlyWhileTheNotifierHangs() async throws {
        let world = try await world()
        let notifier = HangingNotifier(hangAuthorisation: true, hangPosts: true)
        await world.state.attach(notifier: notifier, log: { _ in })
        await world.state.scheduleAlertDelivery()
        while await notifier.hangingCalls == 0 { try await Task.sleep(for: .milliseconds(10)) }

        let replied = Locked(false)
        let reply = Task { () -> HelloReply in
            let reply = await hello(world.state)
            replied.set(true)
            return reply
        }
        let deadline = ContinuousClock.now + .seconds(2)
        while !replied.value, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(replied.value, "hello waited on the notification centre")
        #expect(await reply.value.notificationsAuthorised == nil, "never answered, so not known")
        #expect(await notifier.authorisationCalls == 1, "hello made no notifier call of its own")
        await notifier.answer()
    }

    @Test func helloReportsTheAuthorisationTheAlertRoundsLearnt() async throws {
        let world = try await world(authorised: false)
        await world.state.attach(notifier: world.notifier, log: { _ in })
        #expect(await hello(world.state).notificationsAuthorised == nil)
        await world.state.deliverAlerts()
        #expect(await hello(world.state).notificationsAuthorised == false)
        await world.notifier.set(authorised: true)
        await world.state.deliverAlerts()
        #expect(await hello(world.state).notificationsAuthorised == true)
        #expect(await hello(world.state).draining == false)
    }

    @Test func aRaisedAlertIsPostedAtOnceThenBacksOff() async throws {
        let world = try await world()
        await world.state.attach(notifier: world.notifier, log: { _ in })
        try await recordBackup(.failed(exitCode: 1, reason: "Fatal: unable to open repository"), in: world)
        await world.state.deliverAlerts()
        #expect(await world.notifier.posted.map(\.body) == ["Fatal: unable to open repository"])
        #expect(await world.notifier.titles == ["Backup failed — Home"])
        let saved = try await savedAlerts(world)
        #expect(saved[.backupFailed]?.count == 1)
        #expect(saved[.backupFailed]?.lastNotifiedAt == world.clock.now)

        world.clock.advance(59 * 60)
        await world.state.deliverAlerts()
        #expect(await world.notifier.posted.count == 1)
        world.clock.advance(60)
        await world.state.deliverAlerts()
        #expect(await world.notifier.posted.count == 2)
        #expect(try await savedAlerts(world)[.backupFailed]?.count == 2)
    }

    @Test func aStatusChangeDeliversWithoutBeingAsked() async throws {
        let world = try await world()
        await world.state.attach(notifier: world.notifier, log: { _ in })
        await world.state.alertsDelivered()
        try await recordBackup(.wrongPassword, in: world)
        await world.state.alertsDelivered()
        #expect(await world.notifier.titles == ["Backup failed — Home"])
    }

    @Test func aRefusedPostIsNotCountedAndIsTriedAgain() async throws {
        let world = try await world()
        let lines = Locked<[String]>([])
        await world.notifier.set(refuse: true)
        await world.state.attach(notifier: world.notifier, log: { line in lines.mutate { $0.append(line) } })
        try await recordBackup(.failed(exitCode: 1, reason: "x"), in: world)
        await world.state.deliverAlerts()
        let saved = try await savedAlerts(world)
        #expect(saved[.backupFailed] == AlertNotificationState(raisedAt: world.clock.now, lastNotifiedAt: nil, count: 0))
        #expect(lines.value.contains { $0.contains("backupFailed") && $0.contains(world.plan.id.uuidString) })

        await world.notifier.set(refuse: false)
        world.clock.advance(60)
        await world.state.deliverAlerts()
        #expect(await world.notifier.titles == ["Backup failed — Home"])
        #expect(try await savedAlerts(world)[.backupFailed]?.count == 1)
    }

    /// Posting without permission reports success and shows nothing (spike H3b), so nothing is posted
    /// and nothing counted: the alerts wait, and go out as soon as the agent is allowed to post.
    @Test func withoutPermissionNotificationsOffIsRaisedAndNothingIsPosted() async throws {
        let world = try await world(authorised: nil)
        await world.state.attach(notifier: world.notifier, log: { _ in })
        try await recordBackup(.failed(exitCode: 1, reason: "x"), in: world)
        await world.state.deliverAlerts()
        #expect(await world.notifier.posted.isEmpty)
        let status = await world.state.status()
        #expect(status.plans.first?.alerts == [.backupFailed, .notificationsOff])
        #expect(try await savedAlerts(world)[.backupFailed]?.count == 0)

        await world.notifier.set(authorised: true)
        await world.state.deliverAlerts()
        #expect(await world.notifier.titles == ["Backup failed — Home"])
        #expect(await world.state.status().plans.first?.alerts == [.backupFailed])
        #expect(try await savedAlerts(world)[.notificationsOff] == nil)
    }

    @Test func aClearedAlertIsRemovedAndARaiseAgainNotifiesAtOnce() async throws {
        let world = try await world()
        await world.state.attach(notifier: world.notifier, log: { _ in })
        try await recordBackup(.failed(exitCode: 1, reason: "first"), in: world)
        await world.state.deliverAlerts()
        world.clock.advance(60)
        try await recordBackup(.success(snapshotID: "abc"), in: world)
        await world.state.deliverAlerts()
        #expect(try await savedAlerts(world).isEmpty)

        world.clock.advance(60)
        try await recordBackup(.failed(exitCode: 1, reason: "second"), in: world)
        await world.state.deliverAlerts()
        #expect(await world.notifier.posted.map(\.body) == ["first", "second"])
    }

    @Test func withoutANotifierNothingHappens() async throws {
        let world = try await world()
        try await recordBackup(.failed(exitCode: 1, reason: "x"), in: world)
        await world.state.deliverAlerts()
        #expect(try await savedAlerts(world).isEmpty)
    }

    // MARK: With the runner

    /// A run that finds Full Disk Access missing raises it (and the failed backup) through the runner;
    /// the status change posts both, and the scheduler's tick re-notifies an hour later.
    @Test(.runsRestic) func aRunWithoutFullDiskAccessIsPostedAndTheTickRepeatsIt() async throws {
        let fixture = try await RunnerFixture.make()
        defer { fixture.remove() }
        fixture.fda.set(.missing)
        let notifier = FakeNotifier(authorised: true)
        await fixture.state.attach(notifier: notifier, log: { _ in })
        await fixture.state.alertsDelivered()
        #expect(await notifier.posted.isEmpty)

        _ = try await fixture.runner.runBackup(planID: fixture.planID, trigger: .scheduled)
        await fixture.state.alertsDelivered()
        #expect(await notifier.titles == [
            "Backup failed — Fixture", "Full Disk Access is missing — Restorey can’t read your files",
        ])

        fixture.clock.advance(30 * 60)
        await fixture.runner.refreshStatus()
        await fixture.state.alertsDelivered()
        #expect(await notifier.posted.count == 2)
        fixture.clock.advance(30 * 60)
        await fixture.runner.refreshStatus()
        await fixture.state.alertsDelivered()
        #expect(await notifier.posted.count == 4)
    }

    // MARK: A notification centre that doesn't answer (Ruling R44)

    /// The notifier hangs on every call. Saves, runs and the scheduler's tick carry on regardless, and
    /// delivery finishes once it answers. The limit is a backstop against a hang, not a speed bound: the tick runs a
    /// real backup and its maintenance, which take 30 to 65 s on a busy runner, so it matches the other real-restic
    /// fixture suites (3 minutes). The restic work stays real: the test's claim is that the backup and its
    /// maintenance complete, not only that the notifier is bypassed.
    @Test(.runsRestic)
    func aHungNotifierHoldsNothingUp() async throws {
        let fixture = try await RunnerFixture.make()
        defer { fixture.remove() }
        let notifier = HangingNotifier(hangAuthorisation: true, hangPosts: true)
        await fixture.state.attach(notifier: notifier, log: { _ in }, callTimeout: .seconds(3600))
        while await notifier.hangingCalls == 0 { try await Task.sleep(for: .milliseconds(10)) }

        var renamed = await fixture.plan()
        renamed.name = "Renamed"
        let saved = try await fixture.state.savePlan(SavePlanRequest(plan: renamed, secrets: []))
        #expect(saved.plans.first?.plan.name == "Renamed")

        let core = SchedulerCore(
            clock: ContinuousClock(), now: { fixture.clock.now }, runner: fixture.runner, waitForNetwork: {})
        await core.tick()
        await core.runsFinished()
        // The backup, and the maintenance that followed it in the same run.
        let latest = try #require(await fixture.history().recent.first { $0.operation == .backup })
        guard case .success = latest.outcome else {
            Issue.record("expected the tick’s backup to succeed, got \(latest.outcome)")
            return
        }

        await notifier.answer()
        #expect(await fixture.state.deliverAlerts(waitingAtMost: .seconds(3600)))
    }

    @Test func aTimedOutPostIsNotCountedAndRecovers() async throws {
        let world = try await world()
        let notifier = HangingNotifier(hangAuthorisation: false, hangPosts: true)
        await world.state.attach(notifier: notifier, log: { _ in }, callTimeout: .milliseconds(200))
        try await recordBackup(.failed(exitCode: 1, reason: "x"), in: world)
        await world.state.deliverAlerts()
        #expect(try await savedAlerts(world)[.backupFailed]?.count == 0)

        // The hung post returns (and fails: it was given up on), so the next round may post again.
        await notifier.answer()
        while await !world.state.outstandingNotifierCalls.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        world.clock.advance(60)
        await world.state.deliverAlerts()
        #expect(await notifier.posted.map(\.title) == ["Backup failed — Home"])
        #expect(try await savedAlerts(world)[.backupFailed]?.count == 1)
    }

    // MARK: Unreadable settings (Ruling R45)

    @Test func unreadableSettingsPostOneAgentAlertOnTheBackOff() async throws {
        let dir = try TempDirectory()
        try Data("not json".utf8).write(to: dir.config)
        let clock = TestClock()
        let state = await AgentState(directory: dir.url, secrets: InMemorySecretStore(), now: clock.function)
        let notifier = FakeNotifier(authorised: true)
        await state.attach(notifier: notifier, log: { _ in })
        await state.deliverAlerts()
        let posted = await notifier.posted
        #expect(posted.map(\.title) == ["Restorey has stopped — its settings can’t be read"])
        #expect(posted.first?.identifier == "alert.agent.loadError")
        #expect(posted.first?.body.hasPrefix("config.json can’t be read") == true)

        clock.advance(59 * 60)
        await state.deliverAlerts()
        #expect(await notifier.posted.count == 1)
        clock.advance(60)
        await state.deliverAlerts()
        #expect(await notifier.posted.count == 2)
        // Nothing was written: state.json can't be trusted.
        #expect(!FileManager.default.fileExists(atPath: dir.state.path))
    }

    /// With only state.json unreadable (a newer Restorey's: a corrupt one is set aside and backups carry on) the plans
    /// are listed, stopped, but none of their alerts is posted.
    @Test func unreadableStatePostsNoPlanAlerts() async throws {
        let world = try await world()
        try await recordBackup(.failed(exitCode: 1, reason: "x"), in: world)
        try Data(#"{"schemaVersion": 99, "payload": {"plans": {}}}"#.utf8).write(to: world.dir.state)
        let state = await AgentState(directory: world.dir.url, secrets: InMemorySecretStore(), now: world.clock.function)
        #expect(await state.status().plans.first?.alerts == [.configurationError])
        await state.attach(notifier: world.notifier, log: { _ in })
        await state.deliverAlerts()
        #expect(await world.notifier.titles == ["Restorey has stopped — its settings can’t be read"])
    }

    // MARK: Check-in results (Ruling R46)

    @Test func aRejectedCheckInIsRaisedAndClearedByTheNextSuccess() async throws {
        let base = try await world()
        let plan = try await addPlan("Home", to: base.state, clock: base.clock, checkInURL: "https://hc.example/a")
        _ = try await base.state.deletePlan(base.plan.id)
        let world = World(dir: base.dir, clock: base.clock, state: base.state, plan: plan, notifier: base.notifier)
        await world.state.attach(notifier: world.notifier, log: { _ in })
        await world.state.checkInResult(planID: world.plan.id, status: 503)
        #expect(await world.state.status().plans.first?.alerts == [])

        await world.state.checkInResult(planID: world.plan.id, status: 404)
        #expect(await world.state.status().plans.first?.alerts == [.checkInRejected])
        await world.state.deliverAlerts()
        let posted = await world.notifier.posted
        #expect(posted.map(\.title) == ["Check-in URL rejected — Home"])
        #expect(posted.first?.body.contains("HTTP 404") == true)
        // A 5xx says nothing about the URL: the alert stands.
        await world.state.checkInResult(planID: world.plan.id, status: 502)
        #expect(try await savedAlerts(world)[.checkInRejected] != nil)

        await world.state.checkInResult(planID: world.plan.id, status: 200)
        await world.state.deliverAlerts()
        #expect(await world.state.status().plans.first?.alerts == [])
        #expect(try await savedAlerts(world)[.checkInRejected] == nil)
    }

    // MARK: Saving fails (Ruling R47)

    @Test func aFailedSaveStillRemembersWhatWasPosted() async throws {
        let dir = try TempDirectory()
        let store = AgentStateTests.ControlledStore(AgentState.stateStore(in: dir.url))
        let world = try await world(stateStore: store)
        try await recordBackup(.failed(exitCode: 1, reason: "x"), in: world)
        await store.failEverySave()
        let lines = Locked<[String]>([])
        await world.state.attach(notifier: world.notifier, log: { line in lines.mutate { $0.append(line) } })
        await world.state.deliverAlerts()
        #expect(await world.notifier.posted.count == 1)
        #expect(lines.value.contains { $0.hasPrefix("Couldn't save") })

        world.clock.advance(60)
        await world.state.deliverAlerts()
        world.clock.advance(60)
        await world.state.deliverAlerts()
        #expect(await world.notifier.posted.count == 1)
    }

    // MARK: Restarts and shared banners

    /// A new agent reads the notification state from state.json: an alert notified 10 minutes ago waits
    /// out the rest of its hour.
    @Test func aRestartMidConditionDoesNotRepostAtOnce() async throws {
        let world = try await world()
        await world.state.attach(notifier: world.notifier, log: { _ in })
        try await recordBackup(.failed(exitCode: 1, reason: "x"), in: world)
        await world.state.deliverAlerts()
        #expect(await world.notifier.posted.count == 1)

        world.clock.advance(10 * 60)
        let restarted = await AgentState(directory: world.dir.url, secrets: InMemorySecretStore(), now: world.clock.function)
        let notifier = FakeNotifier(authorised: true)
        await restarted.attach(notifier: notifier, log: { _ in })
        await restarted.deliverAlerts()
        #expect(await notifier.posted.isEmpty)
        world.clock.advance(50 * 60)
        await restarted.deliverAlerts()
        #expect(await notifier.posted.count == 1)
    }

    @Test func fullDiskAccessIsOneBannerForEveryPlan() async throws {
        let world = try await world()
        let second = try await addPlan("Work", to: world.state, clock: world.clock)
        let now = world.clock.now
        for id in [world.plan.id, second.id] {
            try await world.state.updateHistory(id) {
                $0.activeAlerts[.fullDiskAccessMissing] = AlertNotificationState(raisedAt: now, lastNotifiedAt: nil, count: 0)
            }
        }
        await world.state.attach(notifier: world.notifier, log: { _ in })
        await world.state.deliverAlerts()
        #expect(await world.notifier.posted.map(\.identifier) == ["alert.agent.fullDiskAccessMissing"])
        #expect(try await savedAlerts(world)[.fullDiskAccessMissing]?.count == 1)
        #expect(try await savedAlerts(world, plan: second.id)[.fullDiskAccessMissing]?.count == 1)
    }

    // MARK: Check-in URL changes (Ruling R48)

    /// A world whose one plan has a check-in URL that the service has rejected.
    private func rejectedCheckIn() async throws -> World {
        let base = try await world()
        let plan = try await addPlan("Home", to: base.state, clock: base.clock, checkInURL: "https://hc.example/a")
        _ = try await base.state.deletePlan(base.plan.id)
        let world = World(dir: base.dir, clock: base.clock, state: base.state, plan: plan, notifier: base.notifier)
        await world.state.attach(notifier: world.notifier, log: { _ in })
        await world.state.checkInResult(planID: plan.id, status: 404)
        await world.state.deliverAlerts()
        #expect(await world.state.status().plans.first?.alerts == [.checkInRejected])
        return world
    }

    @Test func removingTheCheckInURLClearsTheRejection() async throws {
        let world = try await rejectedCheckIn()
        var plan = world.plan
        plan.hasCheckInURL = false
        _ = try await world.state.savePlan(SavePlanRequest(plan: plan, secrets: []))
        #expect(await world.state.status().plans.first?.alerts == [])
        #expect(try await savedAlerts(world)[.checkInRejected] == nil)
        // A day later nothing is re-notified.
        world.clock.advance(25 * 3_600)
        await world.state.deliverAlerts()
        #expect(await world.notifier.posted.count == 1)
    }

    /// With no URL configured the condition is dropped even if it is still recorded.
    @Test func noCheckInURLDropsTheCondition() {
        var plan = Plan.newHotPlan(
            name: "Home", repository: .raw(repository: "/r", environmentNames: []), origin: .created,
            hostLabel: "mac", sources: ["/s"], exclusions: [], now: Date(timeIntervalSince1970: 0))
        var history = PlanRunHistory()
        history.lastSuccessAt = plan.createdAt
        history.activeAlerts[.checkInRejected] = AlertNotificationState(raisedAt: plan.createdAt, lastNotifiedAt: nil, count: 0)
        func conditions() -> Set<AlertCondition> {
            alertConditions(
                history: history, plan: plan, now: plan.createdAt, fullDiskAccessMissing: nil, notificationsAuthorised: true)
        }
        #expect(conditions().isEmpty)
        plan.hasCheckInURL = true
        #expect(conditions() == [.checkInRejected])
    }

    @Test func changingTheCheckInURLClearsTheRejectionUntilTheNext4xx() async throws {
        let world = try await rejectedCheckIn()
        // The same URL saved again changes nothing.
        _ = try await world.state.savePlan(SavePlanRequest(
            plan: world.plan, secrets: [SecretEntry(key: .checkInURL(world.plan.id), value: "https://hc.example/a")]))
        #expect(await world.state.status().plans.first?.alerts == [.checkInRejected])

        _ = try await world.state.savePlan(SavePlanRequest(
            plan: world.plan, secrets: [SecretEntry(key: .checkInURL(world.plan.id), value: "https://hc.example/b")]))
        #expect(await world.state.status().plans.first?.alerts == [])
        #expect(try await savedAlerts(world)[.checkInRejected] == nil)

        await world.state.checkInResult(planID: world.plan.id, status: 410)
        await world.state.deliverAlerts()
        #expect(await world.state.status().plans.first?.alerts == [.checkInRejected])
        let posted = await world.notifier.posted
        #expect(posted.count == 2)
        #expect(posted.last?.body.contains("HTTP 410") == true)
    }

    // MARK: Calls that stay suspended (Ruling R48)

    /// A hung authorisation call isn't made again while it is suspended, and with no answer ever given
    /// `notificationsOff` isn't raised and nothing is posted.
    @Test func aHungAuthorisationIsCalledOnceAndRaisesNothing() async throws {
        let world = try await world()
        let notifier = HangingNotifier(hangAuthorisation: true, hangPosts: false)
        await world.state.attach(notifier: notifier, log: { _ in }, callTimeout: .milliseconds(50))
        try await recordBackup(.failed(exitCode: 1, reason: "x"), in: world)
        for _ in 0..<5 {
            world.clock.advance(60)
            await world.state.deliverAlerts()
        }
        #expect(await notifier.authorisationCalls == 1)
        #expect(await notifier.postCalls == 0)
        #expect(await world.state.status().plans.first?.alerts == [.backupFailed])

        // Once it answers, the late answer is recorded and the next round posts.
        await notifier.answer()
        while await !world.state.outstandingNotifierCalls.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        await world.state.deliverAlerts()
        #expect(await notifier.posted.map(\.title) == ["Backup failed — Home"])
        #expect(await notifier.authorisationCalls == 2)
    }

    @Test func aTimedOutAuthorisationKeepsTheLastAnswer() async throws {
        let world = try await world()
        let notifier = HangingNotifier(hangAuthorisation: false, hangPosts: false)
        await world.state.attach(notifier: notifier, log: { _ in }, callTimeout: .milliseconds(50))
        await world.state.deliverAlerts()
        await notifier.hangAuthorisationFromNow()
        try await recordBackup(.failed(exitCode: 1, reason: "x"), in: world)
        await world.state.deliverAlerts()
        #expect(await notifier.posted.count == 1)
        #expect(await world.state.status().plans.first?.alerts == [.backupFailed])
        await notifier.answer()
    }

    @Test func aTimedOutAuthorisationKeepsALastDenial() async throws {
        let world = try await world()
        let notifier = HangingNotifier(hangAuthorisation: false, hangPosts: false)
        await notifier.set(authorised: false)
        await world.state.attach(notifier: notifier, log: { _ in }, callTimeout: .milliseconds(50))
        await world.state.deliverAlerts()
        #expect(await world.state.status().plans.first?.alerts == [.notificationsOff])
        await notifier.hangAuthorisationFromNow()
        try await recordBackup(.failed(exitCode: 1, reason: "x"), in: world)
        await world.state.deliverAlerts()
        await world.state.deliverAlerts()
        #expect(await world.state.status().plans.first?.alerts == [.backupFailed, .notificationsOff])
        #expect(await notifier.postCalls == 0)
        await notifier.answer()
    }

    @Test func aHungPostIsNotRepeatedWhileSuspended() async throws {
        let world = try await world()
        let notifier = HangingNotifier(hangAuthorisation: false, hangPosts: true)
        await world.state.attach(notifier: notifier, log: { _ in }, callTimeout: .milliseconds(50))
        try await recordBackup(.failed(exitCode: 1, reason: "x"), in: world)
        for _ in 0..<4 {
            world.clock.advance(60)
            await world.state.deliverAlerts()
        }
        #expect(await notifier.postCalls == 1)
        #expect(try await savedAlerts(world)[.backupFailed]?.count == 0)
        await notifier.answer()
    }

    // MARK: Calls that never return (Ruling R49)

    @Test func aNeverReturningPostIsRetriedAfterTenMinutesAndNotBefore() async throws {
        let world = try await world()
        let notifier = HangingNotifier(hangAuthorisation: false, hangPosts: true)
        let lines = Locked<[String]>([])
        await world.state.attach(
            notifier: notifier, log: { line in lines.mutate { $0.append(line) } }, callTimeout: .milliseconds(50))
        try await recordBackup(.failed(exitCode: 1, reason: "x"), in: world)
        await world.state.deliverAlerts()
        #expect(await notifier.postCalls == 1)

        world.clock.advance(9 * 60)
        await world.state.deliverAlerts()
        world.clock.advance(60)
        await world.state.deliverAlerts()
        #expect(await notifier.postCalls == 1)

        world.clock.advance(1)
        await world.state.deliverAlerts()
        #expect(await notifier.postCalls == 2)
        let key = "post.alert.\(world.plan.id.uuidString).backupFailed"
        #expect(lines.value.filter { $0 == "notifier call \(key) abandoned after 10 minutes" }.count == 1)

        // The abandoned call returns late: the newer call keeps its key.
        let newer = try #require(await world.state.notifierCallToken(key))
        await notifier.resumeOldest()
        await world.state.notifierCallReturned(key, token: UUID())
        try await Task.sleep(for: .milliseconds(200))
        #expect(await world.state.notifierCallToken(key) == newer)
        await world.state.deliverAlerts()
        #expect(await notifier.postCalls == 2)
        await notifier.answer()
    }

    @Test func aNeverReturningAuthorisationRaisesNotificationsOffAfterTenMinutes() async throws {
        let world = try await world()
        let notifier = HangingNotifier(hangAuthorisation: true, hangPosts: false)
        await world.state.attach(notifier: notifier, log: { _ in }, callTimeout: .milliseconds(50))
        try await recordBackup(.failed(exitCode: 1, reason: "x"), in: world)
        await world.state.deliverAlerts()
        world.clock.advance(10 * 60)
        await world.state.deliverAlerts()
        #expect(await world.state.status().plans.first?.alerts == [.backupFailed])
        #expect(await notifier.authorisationCalls == 1)

        world.clock.advance(1)
        await world.state.deliverAlerts()
        #expect(await notifier.authorisationCalls == 2)
        #expect(await world.state.status().plans.first?.alerts == [.backupFailed, .notificationsOff])
        #expect(await notifier.postCalls == 0)

        // A later call answers true: the warning clears and the alert goes out.
        await notifier.answer()
        while await !world.state.outstandingNotifierCalls.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        await world.state.deliverAlerts()
        #expect(await world.state.status().plans.first?.alerts == [.backupFailed])
        #expect(await notifier.posted.map(\.title) == ["Backup failed — Home"])
    }

    // MARK: Problems off, and backups starting and finishing

    private func set(_ settings: NotificationSettings, in world: World) async throws {
        _ = try await world.state.saveNotificationSettings(settings)
    }

    private static let problemsOff = NotificationSettings(backupStarted: false, backupFinished: false, problems: false)
    private static let allOn = NotificationSettings(backupStarted: true, backupFinished: true, problems: true)

    private func attach(_ world: World) async {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        await world.state.attach(
            notifier: world.notifier, log: { _ in }, calendar: calendar, locale: Locale(identifier: "en_AU"))
    }

    private func backupRecord(_ outcome: RunOutcome, _ world: World) -> RunRecord {
        RunRecord(
            id: UUID(), planID: world.plan.id, operation: .backup, trigger: .scheduled, startedAt: world.clock.now,
            endedAt: world.clock.now, outcome: outcome, summary: nil, logFile: "")
    }

    /// Problems off stops the posting only: the alert is raised and saved, so the menu bar still shows it, and it
    /// waits uncounted, going out once Problems is turned back on.
    @Test func problemsOffRaisesButDoesNotPost() async throws {
        let world = try await world()
        try await set(Self.problemsOff, in: world)
        await attach(world)
        try await recordBackup(.failed(exitCode: 1, reason: "Fatal: unable to open repository"), in: world)
        await world.state.deliverAlerts()
        #expect(await world.state.status().plans.first?.alerts == [.backupFailed])
        #expect(try await savedAlerts(world)[.backupFailed]?.count == 0)
        #expect(await world.notifier.posted.isEmpty)

        try await set(.defaults, in: world)
        await world.state.deliverAlerts()
        #expect(await world.notifier.titles == ["Backup failed — Home"])
    }

    @Test func notificationsOffIsNotRaisedWhileProblemsIsOff() async throws {
        let world = try await world(authorised: false)
        try await set(Self.problemsOff, in: world)
        await attach(world)
        try await recordBackup(.failed(exitCode: 1, reason: "x"), in: world)
        await world.state.deliverAlerts()
        #expect(await world.state.status().plans.first?.alerts == [.backupFailed])
    }

    /// Raised while Problems was on, `notificationsOff` clears when it is turned off: it exists to protect them.
    @Test func turningProblemsOffClearsNotificationsOff() async throws {
        let world = try await world(authorised: false)
        await attach(world)
        try await recordBackup(.failed(exitCode: 1, reason: "x"), in: world)
        await world.state.deliverAlerts()
        #expect(await world.state.status().plans.first?.alerts == [.backupFailed, .notificationsOff])
        try await set(Self.problemsOff, in: world)
        await world.state.deliverAlerts()
        #expect(await world.state.status().plans.first?.alerts == [.backupFailed])
    }

    @Test func startedAndFinishedAreNotPostedByDefault() async throws {
        let world = try await world()
        await attach(world)
        await world.state.noteBackupStarted(world.plan, at: world.clock.now)
        await world.state.noteBackupEnded(world.plan, record: backupRecord(.success(snapshotID: "abc"), world))
        await world.state.eventNotesDelivered()
        #expect(await world.notifier.posted.isEmpty)
    }

    @Test func startedAndFinishedArePostedWhenOnInOrder() async throws {
        let world = try await world()
        try await set(Self.allOn, in: world)
        await attach(world)
        await world.state.noteBackupStarted(world.plan, at: world.clock.now)
        await world.state.noteBackupEnded(world.plan, record: backupRecord(.warning(unreadable: 1), world))
        await world.state.eventNotesDelivered()
        let events = await world.notifier.events
        #expect(events.map(\.title) == ["Backing up — Home", "Backed up — Home"])
        #expect(events.last?.body == "1 file couldn’t be read")
        #expect(Set(events.map(\.identifier)) == ["event.\(world.plan.id.uuidString)"])
        #expect(await world.notifier.removed.isEmpty)
    }

    /// Only the one that is on: finished without started, and a backup that saved nothing posts nothing.
    @Test func eachEventFollowsItsOwnSetting() async throws {
        let world = try await world()
        try await set(NotificationSettings(backupStarted: false, backupFinished: true, problems: true), in: world)
        await attach(world)
        await world.state.noteBackupStarted(world.plan, at: world.clock.now)
        await world.state.noteBackupEnded(world.plan, record: backupRecord(.cancelled, world))
        await world.state.noteBackupEnded(world.plan, record: backupRecord(.unchanged, world))
        await world.state.eventNotesDelivered()
        #expect(await world.notifier.events.map(\.body) == ["Nothing new to back up"])
        #expect(await world.notifier.removed == ["event.\(world.plan.id.uuidString)"], "the cancel posted no Backed up")
    }

    /// Every end that posts no "Backed up" takes the plan's "Backing up" away: not only a failure.
    @Test func everyEndWithoutABackedUpRemovesTheStartedNotification() async throws {
        let outcomes: [RunOutcome] = [
            .cancelled, .paused, .stoppedBySystem, .locked, .interrupted, .wrongPassword,
            .failed(exitCode: 1, reason: "x"),
        ]
        for outcome in outcomes {
            let world = try await world()
            try await set(Self.allOn, in: world)
            await attach(world)
            await world.state.noteBackupStarted(world.plan, at: world.clock.now)
            await world.state.noteBackupEnded(world.plan, record: backupRecord(outcome, world))
            await world.state.eventNotesDelivered()
            #expect(await world.notifier.events.map(\.title) == ["Backing up — Home"], "\(outcome)")
            #expect(await world.notifier.removed == ["event.\(world.plan.id.uuidString)"], "\(outcome)")
        }
    }

    /// With Backup finished off, a successful end posts nothing and so takes the "Backing up" away.
    @Test func finishedOffRemovesTheStartedNotificationAtTheEnd() async throws {
        let world = try await world()
        try await set(NotificationSettings(backupStarted: true, backupFinished: false, problems: true), in: world)
        await attach(world)
        await world.state.noteBackupStarted(world.plan, at: world.clock.now)
        await world.state.noteBackupEnded(world.plan, record: backupRecord(.success(snapshotID: "abc"), world))
        await world.state.eventNotesDelivered()
        #expect(await world.notifier.events.map(\.title) == ["Backing up — Home"])
        #expect(await world.notifier.removed == ["event.\(world.plan.id.uuidString)"])
    }

    @Test func eventsAreNotPostedWithoutPermission() async throws {
        for authorised in [nil, false] as [Bool?] {
            let world = try await world(authorised: authorised)
            try await set(Self.allOn, in: world)
            await attach(world)
            await world.state.noteBackupStarted(world.plan, at: world.clock.now)
            await world.state.noteBackupEnded(world.plan, record: backupRecord(.success(snapshotID: "abc"), world))
            await world.state.eventNotesDelivered()
            #expect(await world.notifier.posted.isEmpty)
        }
    }

    /// A stale "Backing up" never sits next to the failure.
    @Test func aFailedBackupRemovesItsStartedNotification() async throws {
        let world = try await world()
        try await set(Self.allOn, in: world)
        await attach(world)
        await world.state.noteBackupStarted(world.plan, at: world.clock.now)
        await world.state.noteBackupEnded(
            world.plan, record: backupRecord(.failed(exitCode: 1, reason: "x"), world))
        await world.state.eventNotesDelivered()
        #expect(await world.notifier.events.map(\.title) == ["Backing up — Home"])
        #expect(await world.notifier.removed == ["event.\(world.plan.id.uuidString)"])
    }

    /// A notification centre that has stopped answering holds the events up by the timeout, no longer.
    @Test func aHungNotifierHoldsEventsUpOnlyByTheTimeout() async throws {
        let world = try await world()
        try await set(Self.allOn, in: world)
        let notifier = HangingNotifier(hangAuthorisation: false, hangPosts: true)
        await world.state.attach(notifier: notifier, log: { _ in }, callTimeout: .milliseconds(50))
        let started = ContinuousClock.now
        await world.state.noteBackupStarted(world.plan, at: world.clock.now)
        await world.state.noteBackupEnded(world.plan, record: backupRecord(.success(snapshotID: "abc"), world))
        await world.state.eventNotesDelivered()
        #expect(ContinuousClock.now - started < .seconds(5))
        await notifier.answer()
    }
}
