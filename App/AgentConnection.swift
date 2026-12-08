import Foundation
import RestoreyCore
import Synchronization

/// Why a call to the agent didn't produce a reply.
enum AgentCallError: Error, Equatable, CustomStringConvertible {
    /// The XPC connection failed or the agent didn't answer in time.
    case unreachable(String)
    /// The agent answered with its own sentence, shown as is.
    case refused(String)
    /// The reply couldn't be decoded.
    case badReply(String)
    /// The connection refused the agent for its signature (`CodeSigning.isRequirementFailure`): an agent still running
    /// after an update replaced its file, which restarts by itself.
    case signatureRejected

    var description: String {
        switch self {
        case .unreachable(let detail): "Restorey couldn’t reach its background process (\(detail))."
        case .refused(let message): message
        case .badReply(let detail): "Restorey’s background process sent a reply it couldn’t read (\(detail))."
        case .signatureRejected: "Restorey’s background process is restarting after an update. Try again in a moment."
        }
    }
}

/// The XPC client for the agent (ported from the spike's `AgentClient`). It exports an `AgentClientXPC`
/// object so the agent can push status, and after an interruption or invalidation it fetches `status`
/// again with back-off (1 s doubling to 60 s), which reconnects and resubscribes. A team-signed app talks
/// only to an agent signed by the same team with the agent's bundle ID (`AgentPeerCheck`).
@MainActor
final class AgentConnection {
    private let serviceName: String
    /// Decided once, from the app's own signature: every connection made gets the same check.
    private let peerCheck: AgentPeerCheck
    private let receiver: StatusReceiver
    private var connection: NSXPCConnection?
    private var resubscribe: Task<Void, Never>?

    /// The app's own signature can't be trusted, so no agent is admitted and every call fails (`AgentPeerCheck.refuseAll`).
    var refusesEveryAgent: Bool {
        if case .refuseAll = peerCheck { true } else { false }
    }

    /// Every status the agent sends: pushes, `status` replies and the replies to mutating calls.
    var onStatus: ((AgentStatus) -> Void)?

    init(installed: InstalledCopy, identity: Identity, log: AppLog) {
        _ = installed
        serviceName = identity.agentLabel
        peerCheck = AgentPeerCheck.decide(
            agentBundleID: identity.agentBundleID, own: OwnSignature.current(),
            declaredTeam: CodeSigning.teamID(in: .main))
        switch peerCheck {
        case .unchecked:
            log.info("The app isn't signed by a team, so its connection to the agent doesn't check the agent's signature")
        case .required:
            log.info("The app's connection to the agent requires \(identity.agentBundleID) signed by its team")
        case .refuseAll(let reason):
            log.error("The app won't talk to any agent: \(reason)")
        }
        receiver = StatusReceiver()
        receiver.connection = self
    }

    // MARK: Calls

    func hello(_ request: HelloRequest) async -> Result<HelloReply, AgentCallError> {
        guard let data = try? XPCCoding.encode(request) else { return .failure(.badReply("hello request")) }
        return await call(HelloReply.self, timeout: .seconds(5)) { $0.hello(data, withReply: $1) }
    }

    func status() async -> Result<AgentStatus, AgentCallError> {
        await statusCall(timeout: .seconds(10)) { $0.status(withReply: $1) }
    }

    /// No timeout: the agent replies once no run is in flight, which can take hours on a first backup.
    func prepareForRestart() async -> Result<DrainReply, AgentCallError> {
        await call(DrainReply.self, timeout: nil) { $0.prepareForRestart(withReply: $1) }
    }

    /// Drains like `prepareForRestart`, but the agent stays up so `unregister()` stops this process. No
    /// timeout, for the same reason.
    func prepareForReregistration() async -> Result<DrainReply, AgentCallError> {
        await call(DrainReply.self, timeout: nil) { $0.prepareForReregistration(withReply: $1) }
    }

    func savePlan(_ request: SavePlanRequest) async -> Result<AgentStatus, AgentCallError> {
        guard let data = try? XPCCoding.encode(request) else { return .failure(.badReply("save request")) }
        return await statusCall(timeout: .seconds(60)) { $0.savePlan(data, withReply: $1) }
    }

    func saveNetworkSettings(_ settings: NetworkSettings) async -> Result<AgentStatus, AgentCallError> {
        guard let data = try? XPCCoding.encode(settings) else { return .failure(.badReply("network settings")) }
        return await statusCall(timeout: .seconds(60)) { $0.saveNetworkSettings(data, withReply: $1) }
    }

    func saveNotificationSettings(_ settings: NotificationSettings) async -> Result<AgentStatus, AgentCallError> {
        guard let data = try? XPCCoding.encode(settings) else { return .failure(.badReply("notification settings")) }
        return await statusCall(timeout: .seconds(60)) { $0.saveNotificationSettings(data, withReply: $1) }
    }

    func saveRestoreSettings(_ settings: RestoreSettings) async -> Result<AgentStatus, AgentCallError> {
        guard let data = try? XPCCoding.encode(settings) else { return .failure(.badReply("restore settings")) }
        return await statusCall(timeout: .seconds(60)) { $0.saveRestoreSettings(data, withReply: $1) }
    }

    /// Runs an upload speed test on the current network and returns once it has ended; a test that fails comes back as
    /// the status with `uploadSpeed.record.lastFailure`, only a refusal is an error. Its status also feeds `onStatus`, like
    /// the status calls'. No timeout shorter than a test's own bounds (25 s, then a 10 s kill), with room for waiting
    /// out another test first.
    func runUploadSpeedTest() async -> Result<AgentStatus, AgentCallError> {
        await statusCall(timeout: .seconds(120)) { $0.runUploadSpeedTest(withReply: $1) }
    }

    /// Empties restic's cache folder; the status carries its new size. A refusal (a backup running) is the error.
    /// Removing many small files can take a while on a large cache.
    func clearResticCache() async -> Result<AgentStatus, AgentCallError> {
        await statusCall(timeout: .seconds(300)) { $0.clearResticCache(withReply: $1) }
    }

    func deletePlan(_ planID: UUID) async -> Result<AgentStatus, AgentCallError> {
        await statusCall(timeout: .seconds(60)) { $0.deletePlan(planID.uuidString, withReply: $1) }
    }

    /// Its status also feeds `onStatus`, like the status calls'.
    func backUpNow(_ planID: UUID?) async -> Result<BackUpNowReply, AgentCallError> {
        let result = await call(BackUpNowReply.self, timeout: .seconds(60)) {
            $0.backUpNow(planID?.uuidString, withReply: $1)
        }
        if case .success(let reply) = result { onStatus?(reply.status) }
        return result
    }

    func pause(_ planID: UUID, for length: PauseLength) async -> Result<AgentStatus, AgentCallError> {
        await statusCall(timeout: .seconds(60)) { proxy, reply in
            guard let request = try? XPCCoding.encode(PauseRequest(planID: planID, length: length)) else {
                return reply(nil, "Restorey couldn’t make the pause request")
            }
            proxy.pause(request, withReply: reply)
        }
    }

    /// The reply says what the Cancel did (`CancelOutcome`; `.unknown` from an agent that doesn't say). Its status also
    /// feeds `onStatus`, like the status calls'.
    func cancel(_ planID: UUID) async -> Result<CancelResult, AgentCallError> {
        let result = await call(CancelResult.self, timeout: .seconds(60)) { $0.cancel(planID.uuidString, withReply: $1) }
        if case .success(let reply) = result { onStatus?(reply.status) }
        return result
    }

    func resume(_ planID: UUID) async -> Result<AgentStatus, AgentCallError> {
        await statusCall(timeout: .seconds(60)) { $0.resume(planID.uuidString, withReply: $1) }
    }

    /// `kitDigest` is the shown kit's `RecoveryKitDocument.digest` (nil checks nothing); `startFirstBackup` is setup's
    /// Start, which starts the first backup together with the confirmation.
    func confirmRecoveryKit(
        _ planID: UUID, kitDigest: String? = nil, startFirstBackup: Bool = false
    ) async -> Result<AgentStatus, AgentCallError> {
        await statusCall(timeout: .seconds(60)) { proxy, reply in
            let request = ConfirmRecoveryKitRequest(planID: planID, kitDigest: kitDigest, startFirstBackup: startFirstBackup)
            guard let message = try? request.message() else {
                return reply(nil, "Restorey couldn’t make the confirmation request")
            }
            proxy.confirmRecoveryKit(message, withReply: reply)
        }
    }

    /// restic retries an unreachable backend for up to 15 minutes, so these allow 20.
    func createRepository(_ planID: UUID) async -> Result<AgentStatus, AgentCallError> {
        await statusCall(timeout: .seconds(1200)) { $0.createRepository(planID.uuidString, withReply: $1) }
    }

    func adopt(_ planID: UUID) async -> Result<AdoptReport, AgentCallError> {
        await call(AdoptReport.self, timeout: .seconds(1200)) { $0.adopt(planID.uuidString, withReply: $1) }
    }

    /// Like `adopt`, restic may retry an unreachable backend for up to 15 minutes.
    func probeRepository(_ planID: UUID) async -> Result<RepositoryProbe, AgentCallError> {
        await call(RepositoryProbe.self, timeout: .seconds(1200)) { $0.probeRepository(planID.uuidString, withReply: $1) }
    }

    /// What `probeRepository` would find with these typed credentials in place of the saved ones, which are left
    /// as they are. 20 minutes, like the probe: restic retries an unreachable backend for up to 15, and the check
    /// may wait its turn in the repository's queue. An agent without this call can't answer: Ruling P-2's handshake
    /// restarts any agent whose build differs from the app's, so the two always match.
    func probeRepositoryCredentials(_ planID: UUID, secrets: [SecretEntry]) async -> Result<RepositoryProbe, AgentCallError> {
        guard let data = try? XPCCoding.encode(CredentialProbeRequest(planID: planID, secrets: secrets)) else {
            return .failure(.badReply("credential probe request"))
        }
        return await call(RepositoryProbe.self, timeout: .seconds(1200)) { $0.probeRepositoryCredentials(data, withReply: $1) }
    }

    /// The plan's snapshots for the Restore Files list. 20 minutes, like the earlier-snapshots preview and for its
    /// reason: it waits its turn in the repository's queue, and restic retries an unreachable backend for up to 15.
    func listSnapshots(_ planID: UUID) async -> Result<SnapshotListReply, AgentCallError> {
        await call(SnapshotListReply.self, timeout: .seconds(1200)) { $0.listSnapshots(planID.uuidString, withReply: $1) }
    }

    /// The backup's listing, compressed, for `SnapshotIndex.parse(compressed:expecting:)`: the agent reads the backup
    /// first when it has no listing, then opens its encrypted listing and sends the contents (the app never sees the
    /// file or its key). The reply is the bytes themselves, not JSON. No timeout: a home folder takes about a minute
    /// the first time, and a timeout would say "unreachable" while the agent reads on.
    func loadIndex(_ request: IndexRequest) async -> Result<Data, AgentCallError> {
        guard let data = try? XPCCoding.encode(request) else { return .failure(.badReply("index request")) }
        return await call(timeout: nil, decode: { $0 }) { $0.loadIndex(data, withReply: $1) }
    }

    /// Stops the read this window asked for.
    func cancelIndexing() async -> Result<AgentStatus, AgentCallError> {
        await statusCall(timeout: .seconds(60)) { $0.cancelIndexing(withReply: $1) }
    }

    /// Starts a restore of a backup into a new folder in Downloads (design of 8 Dec 2026). The reply is the status,
    /// which shows the restore waiting its turn; its progress and its ending come with later statuses.
    func restore(_ request: RestoreRequest) async -> Result<AgentStatus, AgentCallError> {
        guard let data = try? XPCCoding.encode(request) else { return .failure(.badReply("restore request")) }
        return await statusCall(timeout: .seconds(60)) { $0.restore(data, withReply: $1) }
    }

    /// Stops the plan's restore, waiting or running. Its backups are left alone.
    func cancelRestore(_ planID: UUID) async -> Result<AgentStatus, AgentCallError> {
        await statusCall(timeout: .seconds(60)) { $0.cancelRestore(planID.uuidString, withReply: $1) }
    }

    /// What the plan's retention would remove from its earlier snapshots (Task 14b). 20 minutes, like the probes: it
    /// waits its turn in the repository's queue, and restic retries an unreachable backend for up to 15.
    func previewEarlierSnapshots(_ planID: UUID) async -> Result<EarlierSnapshotsPreview, AgentCallError> {
        await call(EarlierSnapshotsPreview.self, timeout: .seconds(1200)) {
            $0.previewEarlierSnapshots(planID.uuidString, withReply: $1)
        }
    }

    /// Removes the confirmed earlier snapshots still in scope. No timeout: it waits behind any backup in the repository's
    /// queue and for another client's lock, and a timeout here would say "unreachable" while the agent goes on removing.
    func removeEarlierSnapshots(_ request: EarlierSnapshotsRequest) async -> Result<EarlierSnapshotsRemoval, AgentCallError> {
        guard let data = try? XPCCoding.encode(request) else { return .failure(.badReply("earlier snapshots request")) }
        return await call(EarlierSnapshotsRemoval.self, timeout: nil) { $0.removeEarlierSnapshots(data, withReply: $1) }
    }

    /// Setup's confirmed removal, run by the agent after the plan's next successful backup.
    func removeEarlierSnapshotsAfterNextBackup(_ request: EarlierSnapshotsRequest) async -> Result<AgentStatus, AgentCallError> {
        guard let data = try? XPCCoding.encode(request) else { return .failure(.badReply("earlier snapshots request")) }
        return await statusCall(timeout: .seconds(60)) { $0.removeEarlierSnapshotsAfterNextBackup(data, withReply: $1) }
    }

    /// One plan's run records, or every plan's when `planID` is nil, newest first. The diagnostic report waits less.
    func history(_ planID: UUID?, timeout: Duration = .seconds(10)) async -> Result<[RunRecord], AgentCallError> {
        await call([RunRecord].self, timeout: timeout) { $0.history(planID?.uuidString, withReply: $1) }
    }

    /// The plan's secrets for the recovery kit. Hold the reply only while the kit is shown.
    func recoveryKit(_ planID: UUID) async -> Result<RecoveryKitSecrets, AgentCallError> {
        await call(RecoveryKitSecrets.self, timeout: .seconds(30)) { $0.recoveryKit(planID.uuidString, withReply: $1) }
    }

    /// The plan's backup as shell text for Terminal, every secret a placeholder (Copy as restic Command). 30 seconds: a
    /// folder on a disk that doesn't answer holds it up to the link look-up's deadline.
    func resticCommand(_ planID: UUID) async -> Result<ResticCommandReply, AgentCallError> {
        await call(ResticCommandReply.self, timeout: .seconds(30)) { $0.resticCommand(planID.uuidString, withReply: $1) }
    }

    func probeFullDiskAccess() async -> Result<AgentStatus, AgentCallError> {
        await statusCall(timeout: .seconds(10)) { $0.probeFullDiskAccess(withReply: $1) }
    }

    func dismissOffMacNote(_ planID: UUID) async -> Result<AgentStatus, AgentCallError> {
        await statusCall(timeout: .seconds(60)) { $0.dismissOffMacNote(planID.uuidString, withReply: $1) }
    }

    /// Waits for the user to answer the agent's prompt.
    func requestNotificationPermission() async -> Result<NotificationPermissionReply, AgentCallError> {
        await call(NotificationPermissionReply.self, timeout: .seconds(600)) {
            $0.requestNotificationPermission(withReply: $1)
        }
    }

    /// Waits for the user to answer the agent's Location prompt, which it needs to read the Wi-Fi name.
    func requestLocationPermission() async -> Result<LocationPermissionReply, AgentCallError> {
        await call(LocationPermissionReply.self, timeout: .seconds(600)) {
            $0.requestLocationPermission(withReply: $1)
        }
    }

    /// Whether Location Services is on for the Mac and the agent's authorisation, without asking.
    func locationAccess() async -> Result<LocationPermissionReply, AgentCallError> {
        await call(LocationPermissionReply.self, timeout: .seconds(15)) { $0.locationAccess(withReply: $1) }
    }

    /// Drops the connection, e.g. after `unregister()`; the next call makes a new one.
    /// The supervisor fetches `status` again once the agent is healthy (`shouldRefetchStatus`), which
    /// resubscribes, so a pending back-off retry is no longer needed.
    func reset() {
        resubscribe?.cancel()
        resubscribe = nil
        connection?.invalidate()
        connection = nil
    }

    // MARK: Plumbing

    private func statusCall(
        timeout: Duration?, _ send: (AgentXPC, @escaping @Sendable (Data?, String?) -> Void) -> Void
    ) async -> Result<AgentStatus, AgentCallError> {
        let result = await call(AgentStatus.self, timeout: timeout, send)
        if case .success(let status) = result { onStatus?(status) }
        return result
    }

    /// Makes one call whose reply is JSON.
    private func call<T: Decodable & Sendable>(
        _ type: T.Type, timeout: Duration?,
        _ send: (AgentXPC, @escaping @Sendable (Data?, String?) -> Void) -> Void
    ) async -> Result<T, AgentCallError> {
        await call(timeout: timeout, decode: { try XPCCoding.decode(T.self, from: $0) }, send)
    }

    /// Makes one call, `decode` turning the reply's bytes into its answer. Exactly one of the reply, the XPC error
    /// handler and the timeout resolves it.
    private func call<T: Sendable>(
        timeout: Duration?, decode: @escaping @Sendable (Data) throws -> T,
        _ send: (AgentXPC, @escaping @Sendable (Data?, String?) -> Void) -> Void
    ) async -> Result<T, AgentCallError> {
        let connection = current()
        return await withCheckedContinuation { (continuation: CheckedContinuation<Result<T, AgentCallError>, Never>) in
            let once = Once(continuation)
            if let timeout {
                once.timer = Task {
                    try? await Task.sleep(for: timeout)
                    guard !Task.isCancelled else { return }
                    once.resume(.failure(.unreachable("no answer within \(timeout.components.seconds) s")))
                }
            }
            // Every closure handed to XPC is @Sendable, so it is nonisolated: XPC calls it on its own queue.
            // A plain closure written here would inherit the main actor, and the Swift 6 runtime traps when
            // XPC calls it off the main queue (the crash in fix round 3).
            let proxy = connection.remoteObjectProxyWithErrorHandler { @Sendable error in
                once.resume(.failure(
                    CodeSigning.isRequirementFailure(error) ? .signatureRejected : .unreachable(error.localizedDescription)))
            }
            guard let agent = proxy as? AgentXPC else {
                once.resume(.failure(.unreachable("no proxy")))
                return
            }
            send(agent) { @Sendable data, error in
                if let data {
                    do {
                        once.resume(.success(try decode(data)))
                    } catch {
                        once.resume(.failure(.badReply(String(describing: error))))
                    }
                } else {
                    once.resume(.failure(.refused(error ?? "Restorey’s background process gave no reason.")))
                }
            }
        }
    }

    private func current() -> NSXPCConnection {
        if let connection { return connection }
        let made = NSXPCConnection(machServiceName: serviceName, options: [])
        // Before resume(): setting it again, or after, is an XPC error. A peer that fails it invalidates the
        // connection, which `lost` handles like any other.
        if let requirement = peerCheck.requirement { made.setCodeSigningRequirement(requirement) }
        made.remoteObjectInterface = NSXPCInterface(with: AgentXPC.self)
        made.exportedInterface = NSXPCInterface(with: AgentClientXPC.self)
        made.exportedObject = receiver
        let key = ObjectIdentifier(made)
        // @Sendable, so nonisolated (see `call`); they hop to the main queue themselves.
        made.interruptionHandler = { @Sendable [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.lost(key, invalidated: false) } }
        }
        made.invalidationHandler = { @Sendable [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.lost(key, invalidated: true) } }
        }
        made.resume()
        connection = made
        return made
    }

    /// An interruption keeps the connection (the next message reaches the restarted agent); an
    /// invalidation drops it. Either way the agent no longer knows about us, so fetch `status` again,
    /// which resubscribes to its pushes.
    private func lost(_ key: ObjectIdentifier, invalidated: Bool) {
        guard let connection, ObjectIdentifier(connection) == key else { return }
        if invalidated { self.connection = nil }
        guard resubscribe == nil else { return }
        resubscribe = Task { [weak self] in
            var delay = Duration.seconds(1)
            while !Task.isCancelled {
                try? await Task.sleep(for: delay)
                guard let self else { return }
                if case .success = await self.status() { break }
                delay = min(delay * 2, .seconds(60))
            }
            // A cancelled task was replaced (or dropped) by reset(); don't clear its successor.
            if !Task.isCancelled { self?.resubscribe = nil }
        }
    }

    fileprivate func received(_ status: AgentStatus) {
        onStatus?(status)
    }
}

/// The exported object the agent pushes `statusChanged` to. Called on an XPC queue; hops to the main
/// queue in arrival order.
private final class StatusReceiver: NSObject, AgentClientXPC, @unchecked Sendable {
    /// Set once, before the first connection is made; read only on the main actor.
    weak var connection: AgentConnection?

    /// Nonisolated (the class has no actor): XPC calls it on its own queue.
    nonisolated func statusChanged(_ status: Data) {
        guard let decoded = try? XPCCoding.decode(AgentStatus.self, from: status) else { return }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.connection?.received(decoded) }
        }
    }
}

/// Resumes a continuation exactly once: the reply, the error handler and the timeout all race.
private final class Once<T: Sendable>: Sendable {
    private let state: Mutex<(continuation: CheckedContinuation<T, Never>?, timer: Task<Void, Never>?)>

    init(_ continuation: CheckedContinuation<T, Never>) {
        state = Mutex((continuation, nil))
    }

    var timer: Task<Void, Never>? {
        get { state.withLock { $0.timer } }
        set { state.withLock { $0.timer = newValue } }
    }

    func resume(_ value: T) {
        let taken = state.withLock { state in
            defer { state = (nil, nil) }
            return state
        }
        taken.timer?.cancel()
        taken.continuation?.resume(returning: value)
    }
}
