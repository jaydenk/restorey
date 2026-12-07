import Foundation
import RestoreyCore

/// The Restore Files window's list of backups (design of 7 Dec 2026): `restic snapshots` for the plan's host label,
/// read into entries the window can show and put into a restore command.
///
/// A short repository action like the earlier-snapshots preview: it waits its turn in the repository's queue, behind a
/// backup, and is never recorded (no history record, no in-progress marker, no run log). It reads the repository and
/// changes nothing; restic takes its ordinary shared lock for it and removes it.
extension PlanRunner {
    /// Every snapshot under the plan's host label, newest first, each classed by who made it. An entry restic lists
    /// with an ID that couldn't safely go into a pasted command, or a time that can't be read, is left out and counted
    /// in the agent's log (the count only).
    public func listSnapshots(planID: UUID) async throws -> SnapshotListReply {
        try await inRepositoryTurn(planID: planID) { [self] session, handle in
            let collector = LineCollector(matching: SnapshotListing.isListing)
            let step = await runStep(
                .snapshots(allHosts: false), trigger: .manual, session: session, handle: handle, collector: collector,
                recorded: false)
            guard case .success = step.record.outcome else {
                return .failure(.operationFailed(
                    "Restorey couldn’t list this plan’s backups: \(Self.explain(step.record.outcome, stoppedReason: step.stoppedReason))"))
            }
            do {
                // restic prints `[]` for a host with no snapshots; nothing at all is read the same way.
                let listing = try SnapshotListing.entries(from: collector.last ?? "[]", plan: session.plan)
                if listing.dropped > 0 {
                    deps.agentLog(
                        "Left \(listing.dropped) snapshots out of the list for plan \(planID.uuidString): restic gave an ID or a time that couldn't be read")
                }
                return .success(SnapshotListReply(entries: listing.entries))
            } catch {
                return .failure(.operationFailed("Restorey couldn’t read restic’s list of snapshots"))
            }
        }.get()
    }
}
