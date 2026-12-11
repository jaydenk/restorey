import Foundation
import RestoreyCore

/// The Restore Files window's list of backups (design of 7 Dec 2026): `restic snapshots` for the plan's host label,
/// read into entries the window can show and put into a restore command.
///
/// It doesn't take a turn in the repository's queue (owner, 8 Dec 2026): behind a backup the list would arrive only
/// when the backup had finished, which is when the person choosing what to restore has stopped waiting. It reads
/// with `--no-lock` instead, as the earlier-snapshots count does, so it runs beside a backup, a restore or another
/// client's prune and neither waits for nor fails on a lock. What that costs: a list read during a tidy can hold a
/// snapshot removed a moment later; restoring it fails with restic's sentence, and the next list drops it.
///
/// Not a run of the plan and never recorded (no history record, no in-progress marker, no run log). It is registered
/// with the state while restic runs, so a drain waits for it. Its handle is its own (`snapshotListHandles`), not among
/// the plan's runs or measurements: Pause Backups and Cancel Backup leave it alone, while a delete of the plan
/// (`stopSnapshotLists`) and the system stopping the agent (`interruptAll`) stop it.
extension PlanRunner {
    /// Every snapshot under the plan's host label, newest first, each classed by who made it. An entry restic lists
    /// with an ID that couldn't safely go into a pasted command, or a time that can't be read, is left out and counted
    /// in the agent's log (the count only).
    public func listSnapshots(planID: UUID) async throws -> SnapshotListReply {
        // Not while a Clear removes restic's cache; registered straight after, so a clear starting later sees it.
        await waitForCacheClear()
        let handle = RunHandle()
        snapshotListHandles[planID, default: []].append(handle)
        defer {
            snapshotListHandles[planID]?.removeAll { $0 === handle }
            if snapshotListHandles[planID]?.isEmpty == true { snapshotListHandles[planID] = nil }
        }
        var session = try await actionSession(planID: planID).get()
        session.context.snapshotsWithoutLock = true
        guard !(await isWindingDown()) else { throw AgentError.draining }
        try await deps.state.beginMeasurement(planID: planID)
        let collector = LineCollector(matching: SnapshotListing.isListing)
        let step = await runStep(
            .snapshots(allHosts: false), trigger: .manual, session: session, handle: handle, collector: collector,
            recorded: false)
        await deps.state.endMeasurement(planID: planID)
        guard case .success = step.record.outcome else {
            throw AgentError.operationFailed(
                "Restorey couldn’t list this plan’s backups: \(Self.explain(step.record.outcome, stoppedReason: step.stoppedReason))")
        }
        do {
            // restic prints `[]` for a host with no snapshots; nothing at all is read the same way.
            let listing = try SnapshotListing.entries(from: collector.last ?? "[]", plan: session.plan)
            if listing.dropped > 0 {
                deps.agentLog(
                    "Left \(listing.dropped) snapshots out of the list for plan \(planID.uuidString): restic gave an ID or a time that couldn't be read")
            }
            // Listings kept for backups that have since been tidied away go now that the list says which remain. A read
            // may be writing at this moment, so its unfinished file stays: the end of a read clears those.
            let caches = cachesRoot
            let keeping = Set(listing.entries.map(\.id))
            Task.detached(priority: .utility) {
                IndexStore.prune(
                    caches: caches, planID: planID, keeping: keeping, limitBytes: IndexStore.limitBytes, unfinished: false)
            }
            return SnapshotListReply(entries: listing.entries)
        } catch {
            throw AgentError.operationFailed("Restorey couldn’t read restic’s list of snapshots")
        }
    }

    /// Stops the plan's lists of backups being fetched. `AgentState.deletePlan` is the way in.
    func stopSnapshotLists(planID: UUID) async {
        for handle in snapshotListHandles[planID] ?? [] {
            guard let process = handle.request(.cancel) else { continue }
            await process.interrupt(.cancel, killAfter: deps.interruptGracePeriod)
        }
    }
}
