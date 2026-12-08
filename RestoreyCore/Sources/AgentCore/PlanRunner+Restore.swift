import Foundation
import RestoreyCore

/// A restore from the app (design of 8 Dec 2026): `restic restore` of one snapshot, whole or one folder or file, into
/// a new folder in Downloads that the agent names and makes.
///
/// - It is its own kind of work, beside the plan's backup run: registered in `restoreHandles` and the state's
///   `restoring`, never in `handles` or `running`. So the plan can back up while it restores (each waits its turn in
///   the repository's queue), Cancel Backup and Pause Backups don't reach it, and its own Cancel doesn't reach a backup.
///   A delete of the plan and the system stopping the agent do reach it; a drain waits for it.
/// - It is recorded, with a run log and the in-progress marker, so History shows it and an agent that dies mid-restore
///   reports it interrupted (`recover`). It is not a backup: it never stops the plan, raises no alert and sends no
///   check-in ping, and the conditions that skip a backup (battery, network) don't apply. A stopped plan can restore.
/// - Nothing on the Mac is replaced or deleted: the target is a folder that didn't exist. What arrived is kept
///   whatever the ending, in a folder marked `(incomplete)` unless everything asked for came back; a folder nothing
///   arrived in is removed.
extension PlanRunner {
    /// Registers the restore and starts it in a task of its own; returns once it is waiting its turn. Refused while
    /// draining, for an unknown or invalid plan, a plan being deleted, and one already restoring.
    public func startRestore(_ request: RestoreRequest) async throws {
        await recovery?.value
        let planID = request.planID
        let plan = try await deps.state.runInputs(planID).plan
        // Checked and set with no suspension between, so two requests can't both pass.
        guard restoreHandles[planID] == nil else {
            throw AgentError.operationFailed(AgentState.alreadyRestoring(plan))
        }
        let handle = RunHandle()
        restoreHandles[planID] = handle
        let session: RunSession
        do {
            session = try await actionSession(planID: planID).get()
            try await deps.state.beginRestore(planID: planID, selection: request.selection)
        } catch {
            if restoreHandles[planID] === handle { restoreHandles[planID] = nil }
            throw error
        }
        let startedAt = deps.now()
        restoreRequests[ObjectIdentifier(handle)] = (request, startedAt)
        restores[planID] = Task {
            let report = await restore(request, session: session, handle: handle, startedAt: startedAt)
            restoreRequests[ObjectIdentifier(handle)] = nil
            // Ended while it waited (`stopRestore`): its ending is already told, and the plan may have a newer restore.
            guard restoresEndedWaiting.remove(ObjectIdentifier(handle)) == nil else { return report }
            if restoreHandles[planID] === handle { restoreHandles[planID] = nil }
            await deps.state.endRestore(planID: planID, report: report)
            return report
        }
    }

    /// Stops the plan's restore. One running is cancelled (SIGINT, then SIGKILL) and ends when restic has. One still
    /// waiting its turn ends here and now, cancelled: its turn may be hours away behind a backup, and neither the
    /// window nor a delete of the plan should wait for that. Cancel Restore and `AgentState.deletePlan` are the ways in.
    func stopRestore(planID: UUID) async {
        guard let handle = restoreHandles[planID] else { return }
        let key = ObjectIdentifier(handle)
        // The request and the check with no suspension between them, as in `restoreInTurn`: the restore is either
        // seen waiting here, and finds the request when its turn comes, or it is already in its turn.
        let process = handle.request(.cancel)
        guard restoresInTurn.contains(key) else {
            guard restoresEndedWaiting.insert(key).inserted, let (request, startedAt) = restoreRequests[key] else { return }
            restoreHandles[planID] = nil
            await deps.state.endRestore(planID: planID, report: RestoreReport(
                selection: request.selection, snapshotTime: request.snapshotTime, destination: nil, startedAt: startedAt,
                endedAt: deps.now(), ending: .cancelled))
            return
        }
        guard let process else { return }
        await process.interrupt(.cancel, killAfter: deps.interruptGracePeriod)
    }

    /// Waits for the latest restore started for the plan and returns its report. For tests.
    func waitForRestore(planID: UUID) async -> RestoreReport? {
        await restores[planID]?.value
    }

    // MARK: The restore

    private func restore(
        _ request: RestoreRequest, session: RunSession, handle: RunHandle, startedAt: Date
    ) async -> RestoreReport {
        let ended = await deps.queues.run(repository: session.key) { [self] () async -> RestoreEnded in
            await restoreInTurn(request, session: session, handle: handle)
        }
        return RestoreReport(
            selection: request.selection, snapshotTime: request.snapshotTime, destination: ended.destination?.path,
            startedAt: startedAt, endedAt: deps.now(), ending: ended.ending)
    }

    private struct RestoreEnded: Sendable {
        var ending: RestoreEnding
        /// The folder as it is now named. Nil: none was made, or it was removed.
        var destination: URL?
    }

    /// The restore's turn of the repository's queue. Registered with the state as a repository job from here (a
    /// delete waits for it), as `inRepositoryTurn` does.
    private func restoreInTurn(_ request: RestoreRequest, session: RunSession, handle: RunHandle) async -> RestoreEnded {
        let planID = request.planID
        // Asked to stop while it waited: nothing was started and no folder made.
        if let intent = handle.intent { return RestoreEnded(ending: intent == .cancel ? .cancelled : .interrupted) }
        // From here a stop reaches restic (`stopRestore`). No suspension since the check above.
        restoresInTurn.insert(ObjectIdentifier(handle))
        defer { restoresInTurn.remove(ObjectIdentifier(handle)) }
        guard !(await isWindingDown()) else { return RestoreEnded(ending: .failed(Self.restoreFailed(AgentError.draining.message))) }
        do {
            try await deps.state.beginMeasurement(planID: planID)
        } catch {
            return RestoreEnded(ending: .failed(Self.restoreFailed((error as? AgentError)?.message ?? "\(error)")))
        }
        let ended = await runRestore(request, session: session, handle: handle)
        await deps.state.endMeasurement(planID: planID)
        return ended
    }

    private func runRestore(_ request: RestoreRequest, session: RunSession, handle: RunHandle) async -> RestoreEnded {
        let plan = session.plan
        let fm = FileManager.default
        let name = RestoreDestination.name(
            for: request.selection, planName: plan.name, snapshotTime: request.snapshotTime, calendar: .current,
            locale: .current)
        let target = RestoreDestination.unused(name, in: Self.downloads(home: deps.homeDirectory)) {
            fm.fileExists(atPath: $0.path)
        }
        do {
            // Made here, never by restic: it must not exist before (`withIntermediateDirectories` false on the last
            // part), so a restore can't write into a folder that was already there.
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.createDirectory(at: target, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        } catch {
            return RestoreEnded(ending: .failed(
                "Restorey couldn’t make a folder in Downloads to restore into: \(error.localizedDescription)"))
        }
        let marker = RunningRestore(destination: target.path, snapshotTime: request.snapshotTime)
        await write(plan.id) { $0.runningRestore = marker }
        await deps.state.restoreStarted(planID: plan.id)

        var session = session
        session.context.restoreTarget = target
        let step = await runStep(.restore(request.selection), trigger: .manual, session: session, handle: handle)
        let termination = step.termination
        let ending = RestoreEnding.read(
            outcome: step.record.outcome, summary: termination?.restoreSummary, errors: termination?.messages ?? [],
            droppedErrors: termination?.droppedErrorCount ?? 0, exitErrorMessage: termination?.exitErrorMessage,
            selection: request.selection,
            failureSentence: Self.restoreFailed(Self.explain(step.record.outcome, stoppedReason: step.stoppedReason)))
        let destination = Self.settle(target, complete: ending.isComplete)
        // No `stoppedReason`: a restore that meets a wrong password reports it and leaves the plan's schedule alone.
        var record = step.record
        record.outcome = ending.recordOutcome(from: record.outcome)
        // The folder's marker goes in the same write as the in-progress record: an agent that dies after this finds
        // neither, and never takes a finished restore's folder for an unfinished one.
        await commit(record, plan: plan, clearingRunningRestore: true)
        return RestoreEnded(ending: ending, destination: destination)
    }

    static func restoreFailed(_ reason: String) -> String {
        var reason = reason
        while reason.hasSuffix(".") { reason.removeLast() }
        return "Restorey couldn’t restore: \(reason)."
    }

    static func downloads(home: URL) -> URL { home.appendingPathComponent("Downloads", isDirectory: true) }

    /// Whether `path` is a folder a restore of this agent's makes: directly in Downloads and named as one
    /// (`RestoreDestination.name`). Recovery reads the path from the state file, and acts on nothing else.
    static func isRestoreFolder(_ path: String, home: URL) -> Bool {
        let url = URL(fileURLWithPath: path).standardizedFileURL
        return url.deletingLastPathComponent().path == downloads(home: home).standardizedFileURL.path
            && url.lastPathComponent.hasPrefix("Restored ")
    }

    /// What becomes of the restore's folder once restic has ended: removed when nothing arrived in it, left as it is
    /// when everything asked for did, and otherwise renamed to say it is incomplete. Returns where it is now, or nil.
    /// Only ever a folder this agent made for this restore.
    static func settle(_ target: URL, complete: Bool) -> URL? {
        let fm = FileManager.default
        guard let contents = try? fm.contentsOfDirectory(atPath: target.path) else { return nil }
        if contents.isEmpty {
            // `rmdir`, which removes only an empty folder: nothing that arrived since the look above can go with it.
            return rmdir(target.path) == 0 ? nil : target
        }
        if complete { return target }
        let marked = RestoreDestination.incomplete(target) { fm.fileExists(atPath: $0.path) }
        do {
            try fm.moveItem(at: target, to: marked)
            return marked
        } catch {
            return target
        }
    }
}
