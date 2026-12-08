import Foundation
import RestoreyCore

/// The app's run actions and the runner's view of the plans. Every action is refused while draining or
/// in the config-error state (Ruling R27), then handed to the attached `PlanRunner`.
extension AgentState {
    /// Called once at startup, after the runner is built with this state.
    public func attach(runner: PlanRunner) {
        self.runner = runner
    }

    /// Backs up one plan, or every plan that may run when `id` is nil, in the background. Ignores the
    /// schedule but not the pre-run conditions. The reply shows the plan running. A refusal is written to
    /// `agent.log` as well as returned (final review M5): a Back Up Now that did nothing is otherwise
    /// invisible. The reasons never name a secret. A plan already backing up is not a refusal: the reply says
    /// so (`BackUpNowReply.alreadyRunning`).
    public func backUpNow(_ id: UUID?) async throws -> BackUpNowReply {
        do {
            try requireRunnable(id)
            return try await requireRunner().backUpNow(id)
        } catch let error as AgentError {
            agentLog("Refused Back Up Now of \(id.map { "plan \($0.uuidString)" } ?? "every plan"): \(error.message)")
            throw error
        }
    }

    /// Runs `restic init` for the plan: the only call that ever does. Refused when a repository exists.
    public func createRepository(_ id: UUID) async throws -> AgentStatus {
        try requireRunnable(id)
        return try await requireRunner().createRepository(planID: id)
    }

    /// Reads an existing repository's snapshots for every host. Never forgets anything.
    public func adopt(_ id: UUID) async throws -> AdoptReport {
        try requireRunnable(id)
        return try await requireRunner().adopt(planID: id)
    }

    /// What is at the plan's repository address: nothing, or a repository its password opens (Ruling P2-2).
    /// Setup's "Check" calls it after saving the plan, so it runs before the recovery kit is confirmed.
    public func probeRepository(_ id: UUID) async throws -> RepositoryProbe {
        try requireRunnable(id)
        return try await requireRunner().probeRepository(planID: id)
    }

    /// What `probeRepository` would find with `candidates` (typed credentials Settings is about to save) in place of
    /// the keychain's (Ruling R2). A check, not a run: nothing is saved, no record is kept, and the plan isn't shown
    /// backing up (`PlanRunner.checkCredentials`). Only the plan's own password, storage keys and environment values
    /// can be sent; the check-in URL isn't a credential.
    public func probeRepository(_ id: UUID, candidates: [SecretEntry]) async throws -> RepositoryProbe {
        try requireRunnable(id)
        let plan = try requirePlan(id)
        guard candidates.allSatisfy({ $0.key.planID == id }) else { throw AgentError.foreignSecret }
        let allowed = Self.credentialKeys(of: plan)
        guard candidates.allSatisfy({ allowed.contains($0.key) }) else {
            throw AgentError.invalidRequest("only the plan’s password, storage keys and environment values can be checked")
        }
        let values = Dictionary(candidates.map { ($0.key, $0.value) }, uniquingKeysWith: { _, last in last })
        return try await requireRunner().checkCredentials(planID: id, candidates: values)
    }

    /// What the plan's retention would remove from its earlier snapshots (Task 14b): those this Mac made before an
    /// adoption, and those of the plan's previous folder lists. A dry run that takes no lock: nothing is removed or
    /// recorded.
    public func previewEarlierSnapshots(_ id: UUID) async throws -> EarlierSnapshotsPreview {
        try requireRunnable(id)
        return try await requireRunner().previewEarlierSnapshots(planID: id)
    }

    /// The snapshots under the plan's host label, newest first, for the Restore Files list. Reads no secret into the
    /// reply, changes nothing and records nothing; waits its turn in the repository's queue. Refused like the
    /// earlier-snapshots preview: while draining, in the config-error state, and for a plan that can't run.
    public func listSnapshots(_ id: UUID) async throws -> SnapshotListReply {
        try requireRunnable(id)
        return try await requireRunner().listSnapshots(planID: id)
    }

    /// The backup's contents for the Restore Files window (design of 8 Dec 2026, browsing): its listing's compressed
    /// contents, read into a listing first when there is none. The listing is encrypted and only the agent opens it;
    /// the app parses what this returns. Refused while draining and for an unknown plan.
    public func loadIndex(_ request: IndexRequest) async throws -> Data {
        try requireRunnable(request.planID)
        return try await requireRunner().loadIndex(request)
    }

    /// Stops the read the window asked for, if one is under way. Allowed while draining: it only stops work.
    public func cancelIndexing() async throws -> AgentStatus {
        try requireLoaded()
        await runner?.cancelIndexing(for: .window)
        return status()
    }

    /// Starts a restore from the app (design of 8 Dec 2026) and returns the status, which shows it waiting its turn.
    /// The files go into a new folder in Downloads that the agent names. Refused while draining, in the config-error
    /// state, for an unknown or invalid plan, and for one already restoring. A stopped plan can restore.
    public func startRestore(_ request: RestoreRequest) async throws -> AgentStatus {
        try requireRunnable(request.planID)
        try await requireRunner().startRestore(request)
        return status()
    }

    /// Stops the plan's restore, waiting or running; its backups are left alone. Allowed while draining, like
    /// Cancel Backup, since it only stops work. With no restore the status comes back unchanged.
    public func cancelRestore(_ id: UUID) async throws -> AgentStatus {
        try requireLoaded()
        _ = try requirePlan(id)
        await runner?.stopRestore(planID: id)
        return status()
    }

    /// Removes the confirmed earlier snapshots that a fresh preview still puts in the confirmation's action, and
    /// records it (Task 14b). A confirmation the plan can't have (`EarlierSnapshotsConfirmation.problem`) is refused
    /// before restic runs.
    public func removeEarlierSnapshots(_ request: EarlierSnapshotsRequest) async throws -> EarlierSnapshotsRemoval {
        try requireRunnable(request.planID)
        let plan = try requirePlan(request.planID)
        if let problem = request.confirmation.problem(for: plan) { throw AgentError.invalidRequest(problem) }
        return try await requireRunner().removeEarlierSnapshots(planID: plan.id, confirmation: request.confirmation)
    }

    /// Setup's confirmed removal (Task 14b): kept with the plan's history and run after its next backup that saves the
    /// data, so a setup that fails never deletes anything. A later confirmation replaces an earlier one.
    public func removeEarlierSnapshotsAfterNextBackup(_ request: EarlierSnapshotsRequest) async throws -> AgentStatus {
        try requireRunnable(request.planID)
        let plan = try requirePlan(request.planID)
        if let problem = request.confirmation.problem(for: plan) { throw AgentError.invalidRequest(problem) }
        let confirmation = request.confirmation
        return try await updateHistory(plan.id) {
            $0.pendingEarlierRemoval = confirmation
            $0.pendingEarlierRemovalFailures = nil
        }
    }

    /// The secrets that open a plan's repository.
    static func credentialKeys(of plan: Plan) -> Set<SecretKey> {
        Set(plan.credentialKeys)
    }

    /// Runs the Full Disk Access probe now and pushes the status (Ruling P2-11). Changes no file, so it is
    /// answered while draining and in the config-error state (where `fdaMissing` stays nil).
    public func probeFullDiskAccess() async throws -> AgentStatus {
        try await requireRunner().probeFullDiskAccess()
    }

    /// Runs an upload speed test on the current network now, or joins one in flight, and returns the status once it has
    /// ended. A test that fails is not an error: the status carries the failure. Refused with the sentence for why when
    /// no test may run (`SpeedTestRefusal`), while draining and in the config-error state.
    public func runUploadSpeedTest() async throws -> AgentStatus {
        try requireMutable()
        return try await requireRunner().testUploadSpeedNow()
    }

    /// Empties restic's cache folder and returns the status with its new size (`PlanRunner.clearResticCache`). Refused
    /// with `cacheBusy` while restic runs or waits to run, while draining and in the config-error state.
    public func clearResticCache() async throws -> AgentStatus {
        try requireMutable()
        try await requireRunner().clearResticCache()
        return status()
    }

    func requireRunner() throws -> PlanRunner {
        guard let runner else { throw AgentError.runnerUnavailable }
        return runner
    }

    // MARK: For the runner

    /// The plan as configured and its history.
    func runInputs(_ id: UUID) throws -> (plan: Plan, history: PlanRunHistory) {
        (try requirePlan(id), runState.plans[id] ?? PlanRunHistory())
    }

    /// Every configured plan with its history; empty in the config-error state, where nothing may run.
    func allRunInputs() -> [(plan: Plan, history: PlanRunHistory)] {
        guard loadError == nil else { return [] }
        return config.plans.map { ($0, runState.plans[$0.id] ?? PlanRunHistory()) }
    }

    /// Records the latest Full Disk Access probe for `AgentStatus.fdaMissing`, and pushes the status when
    /// it changed, or always with `pushingAlways`.
    @discardableResult
    func noteFullDiskAccess(_ result: FDAProbeResult, pushingAlways: Bool = false) -> AgentStatus {
        let missing: Bool? =
            switch result {
            case .granted: false
            case .missing: true
            case .cannotVerify: nil
            }
        guard missing != fdaMissing || pushingAlways else { return status() }
        fdaMissing = missing
        return pushStatus()
    }
}
