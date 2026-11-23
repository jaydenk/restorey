import AgentCore
import AppKit
import Foundation
import MetricKit
import OSLog
import RestoreyCore

// The agent is started by launchd from the LaunchAgent plist embedded in the app bundle.
// A real NSApplication run loop gives it a full app identity for UserNotifications.

// restic runs this same executable as its password command and S3 credential_process. That mode asks
// the running agent over XPC and exits: it must branch before NSApplication and before any listener.
if let code = HelperMode.exitCode(arguments: CommandLine.arguments) { exit(code) }

// Only the launchd job for this build's label runs the agent (Ruling R66). Decided before anything touches
// the identity's files: no agent.log line, no config or state, no listener, recovery or scheduler. An
// unreadable identity is left to the start-up below, which logs it to os_log and stays idle.
if let identity = try? Identity.fromBundle(.main) {
    switch AgentLaunchRole.decide(environment: ProcessInfo.processInfo.environment, label: identity.agentLabel) {
    case .launchdJob:
        break
    case .testHost:
        // XCTest injects its bundle once the application has finished launching; the tests drive the code
        // they need with their own directories and fakes.
        let host = NSApplication.shared
        host.setActivationPolicy(.prohibited)
        host.run()
        exit(0)
    case .refused(let reason):
        // A stray copy (launched by hand or by another program) isn't a launchd job, so it simply exits. If the
        // real job were ever refused (for example if launchd stopped setting XPC_SERVICE_NAME), KeepAlive would
        // respawn it at launchd's throttle, about every 10 s, logging this line each time while the app reports
        // the agent unreachable. That loud failure is chosen over a second agent writing the same state (R66).
        Logger(subsystem: identity.rootID, category: "agent").error("Not starting the agent: \(reason, privacy: .public)")
        exit(AgentLaunchRole.refusedExitStatus)
    }
}

/// The binary this process was started from, recorded now: an install can replace the file while this
/// process keeps running the old one, and `hello` lets the app tell (fix round 3).
let launchFingerprint = Bundle.main.executableURL.flatMap(ExecutableFingerprint.of)

/// Whether the file at this process's executable path is no longer the binary it was started from (an
/// update replaced the bundle), so a restic it starts would run a helper it refuses (Ruling R55). An
/// unreadable file counts as replaced. Without a launch fingerprint nothing can be compared: false, or
/// the agent would restart for ever.
func executableReplaced() -> Bool {
    guard let launchFingerprint else { return false }
    guard let url = Bundle.main.executableURL else { return true }
    return ExecutableFingerprint.of(url) != launchFingerprint
}

/// Objects that must live as long as the process: the XPC listener and its delegate (the listener
/// holds its delegate weakly), and the MetricKit subscriber.
var keptAlive: [AnyObject] = []

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)

/// launchd sends SIGTERM at logout, restart and shutdown, then SIGKILL after the job's exit timeout. The
/// default action would kill the agent mid-run and the next start would record a false failure, so the
/// agent stops its runs itself and exits (Ruling R67). Installed before anything starts; until the state
/// exists there is nothing to stop, so the agent simply exits.
let systemStop = SystemStop()
signal(SIGTERM, SIG_IGN)
let terminationSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
terminationSource.setEventHandler { systemStop.stop() }
terminationSource.resume()

do {
    let identity = try Identity.fromBundle(.main)
    let log = AppLog(identity: identity, kind: .agent)
    log.info("Agent started, label \(identity.agentLabel), pid \(getpid())")

    let diagnostics = Diagnostics(
        directory: identity.logsDirectory().appendingPathComponent("diagnostics", isDirectory: true), log: log)
    MXMetricManager.shared.add(diagnostics)
    keptAlive.append(diagnostics)

    if let team = CodeSigning.teamID(in: .main) {
        // Started now, so the network path is known by the first run.
        let observers = SystemObservers(log: log)
        keptAlive.append(observers)
        let scheduler = Scheduler(log: log)
        Task { @MainActor in
            let secrets = KeychainSecretStore(service: identity.rootID, accessGroup: identity.keychainAccessGroup)
            // One store for the runner's writes and the state's deletes of a plan's logs.
            let runLogs = RunLogStore(identity: identity)
            let state = await AgentState(
                directory: identity.applicationSupportDirectory(), secrets: secrets, runLogs: runLogs, now: { Date() })
            systemStop.attach(state: state)
            if let configError = await state.status().configError {
                log.error("Not running any plan until the settings are fixed: \(configError)")
            }
            if let setAside = await state.stateSetAside { log.error(setAside) }
            // After a restart drain, the app's or the agent's own when it finds its executable replaced.
            await state.attach(
                restartExit: {
                    // Give a reply time to leave before exiting; launchd's KeepAlive starts the new binary.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { exit(0) }
                },
                log: { log.info($0) })
            let notifier = Notifier()
            await state.attach(notifier: notifier, log: { log.info($0) })
            // Refused run actions (final review M5). Info, as before: a refusal is an answer, not a fault.
            await state.attach(agentLog: { log.info($0) })
            // Before anything can read or save a plan: a default exclusion added since a plan was made reaches it once.
            await state.addNewDefaultExclusions(home: FileManager.default.homeDirectoryForCurrentUser)
            // Made here, on the main thread, whose run loop delivers Core Location's reports.
            let location = LocationPermission()
            let service = AgentService(
                state: state, log: log, notifier: notifier, location: location,
                executableFingerprint: launchFingerprint, plansChanged: { scheduler.nudge(.configChanged) })
            let listener = AgentListener(service: service, log: log)
            await state.setStatusObserver { listener.broadcast($0) }
            keptAlive.append(listener)
            keptAlive.append(listener.listen(identity: identity, team: team))

            let helper = HelperListener(
                responder: HelperResponder(
                    state: state, secrets: secrets, supervised: .shared, now: { Date() }),
                log: log)
            keptAlive.append(helper)
            keptAlive.append(helper.listen(identity: identity, team: team))

            // restic runs this executable for the password and S3 keys, so it must be the real path.
            // Without one, fail closed: no runner, and the app's run actions say the agent isn't ready.
            guard let executable = Bundle.main.executableURL?.resolvingSymlinksInPath() else {
                log.error("The agent can't find its own executable, so it won't run any backup")
                return
            }
            let runner = PlanRunner(dependencies: RunnerDependencies(
                state: state, secrets: secrets, queues: RepositoryQueues(), supervisor: .shared,
                logStore: runLogs,
                checkIn: CheckInService(
                    secrets: secrets, session: CheckInService.makeSession(),
                    log: { line, level in level == .error ? log.error(line) : log.info(line) },
                    onResult: { planID, status in await state.checkInResult(planID: planID, status: status) }),
                // <app>/Contents/Helpers/restic, beside this agent's own bundle.
                resticExecutable: Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("restic"),
                helperExecutable: executable,
                cacheDirectory: identity.cachesDirectory().appendingPathComponent("restic", isDirectory: true),
                credentialsDirectory: identity.applicationSupportDirectory(),
                homeDirectory: FileManager.default.homeDirectoryForCurrentUser,
                logSubsystem: identity.rootID,
                fdaProbe: { FullDiskAccessProbe.probe() },
                preflightEnvironment: { observers.preflightEnvironment() },
                now: { Date() },
                sleepPrevention: SleepPrevention(api: SystemObservers.sleepAssertions) { log.error($0) },
                agentLog: { log.error($0) },
                agentInfo: { log.info($0) },
                binaryReplaced: { executableReplaced() },
                cloudOnlySkipped: CloudOnlySkipped.counter(home: FileManager.default.homeDirectoryForCurrentUser),
                // Items apps mark as not for backup (Task 15c); each run's list goes in <Application Support>/not-for-backup.
                markedItems: SpotlightMarkedItems(),
                // The upload speed per network, for a Mac-wide limit given as a percentage: macOS's networkQuality,
                // results in <Application Support>/upload-speeds.json. The Wi-Fi name comes through
                // `preflightEnvironment` (CoreWLAN, never a Location prompt).
                speedTester: SpeedTester(
                    store: AgentState.uploadSpeedsStore(in: identity.applicationSupportDirectory()),
                    run: { await NetworkQuality.run(now: { Date() }) },
                    now: { Date() },
                    log: { log.info($0) })))
            keptAlive.append(runner)
            systemStop.attach(runner: runner)
            // Recovery runs to completion before the runner is attached, so a run action that arrives
            // meanwhile is refused as "still starting up" rather than racing recovery. It runs after the
            // helper listener is up, because the unlock asks it for the repository password.
            await runner.recoverAfterStart()
            await state.attach(runner: runner)
            log.info("Recovery finished; the runner is accepting runs")
            // The runner notices a replaced executable only before a restic step, and the app can't ask an agent whose
            // file was replaced to restart (its connection refuses this process's signature), so check every few
            // seconds. Started after recovery, so the restart drain can't stop recovery's own restic.
            Task {
                await ReplacementWatch.run(
                    replaced: { executableReplaced() }, onReplaced: { await state.restartForReplacedBinary() })
            }
            // The 400-day run-log retention (Ruling R70): now, then daily from the scheduler's tick.
            await runner.pruneRunLogsIfDue()

            // Only now, so no scheduled run races recovery (the scheduler's own recoverAfterStart() call
            // returns at once). A drain asked for during recovery means the agent is about to exit.
            guard !(await state.isDraining) else {
                log.info("Not starting the scheduler: the agent is finishing up before a restart")
                return
            }
            scheduler.start(runner: runner, observers: observers)
            let workspace = WorkspaceObserver()
            workspace.start(
                onWake: { scheduler.nudge(.wake) },
                onMount: { scheduler.nudge(.volumeMounted($0)) })
            keptAlive.append(workspace)
            // A backup skipped for the network or the battery runs when that changes, not a whole interval later.
            observers.onNetworkChange { scheduler.nudge($0 == .restored ? .networkRestored : .networkChanged) }
            observers.onPowerConnected { scheduler.nudge(.powerConnected) }
        }
    } else {
        // Exiting would make launchd's KeepAlive respawn the agent in a loop. Stay up, unreachable,
        // and let the app's heartbeat report it.
        log.error("RestoreyTeamID is missing or malformed in Info.plist; not starting the XPC listener")
    }
} catch {
    // No identity means no root ID for the log subsystem, so use the bundle identifier. As above,
    // never exit: log once and idle with no listener.
    Logger(subsystem: Bundle.main.bundleIdentifier ?? "Restorey", category: "agent")
        .fault("Agent cannot read its identity from Info.plist, so it will stay idle: \(String(describing: error), privacy: .public)")
}

app.run()
