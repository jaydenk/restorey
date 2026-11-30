import Foundation
import RestoreyCore

/// The folder-listings check (spec 2026-11-30-folder-listings-check): what a backup stored of folder listings,
/// measured from the pack files restic's cache for the repository gained while it ran, and whether that is unusually
/// large for the plan (`ListingsGrowth`). Never a failure: a backup with no figure, or a flagged one, ends as it would
/// have, and is pinged, retained and alerted on as before.
///
/// Everything here reads the disk (`CachePacks`) and runs inside a backup, never while building the status.
extension PlanRunner {
    /// The repository's cache folder as it was right before restic started, for `listingsMeasured`.
    struct ListingsBefore: Sendable {
        var repositoryID: String
        var dataFolder: URL
        var packs: CachePacks
    }

    /// What a backup's record keeps of the check.
    struct ListingsMeasurement: Sendable, Equatable {
        var stored: Int64
        var growth: ListingsGrowth?
        var isFirstBackup: Bool
    }

    private static let listingsLogLocale = Locale(identifier: "en_AU")

    /// Reads the ID of the plan's repository with `restic cat config` (no lock, nothing recorded) and keeps it as
    /// `PlanRunHistory.repositoryID`, which names the repository's folder in restic's cache. The caller runs it after a
    /// backup that opened the repository, in that backup's turn of the repository's queue, when no ID is kept: never
    /// before a backup, where this networked command would refuse another plan's speed test (`runSpeedTest`), so the
    /// measuring starts from the next backup. A failure is logged to `agent.log`, and the next backup tries again.
    func readRepositoryIDForListings(session: RunSession, handle: RunHandle, trigger: RunTrigger) async {
        let plan = session.plan
        // `cat config` prints the configuration as indented JSON on stdout, none of whose lines is a restic message, so
        // the collector gets each line as it came; anything else mixed in fails the parse, which gives nil.
        let collector = LineCollector(matching: { _ in true })
        let step = await runStep(
            .catConfig, trigger: trigger, session: session, handle: handle, collector: collector, recorded: false)
        let problem: String
        if case .success = step.record.outcome {
            if let id = RepositoryConfig.id(fromCatConfig: collector.all.joined(separator: "\n")) {
                await write(plan.id) { $0.repositoryID = id }
                return
            }
            problem = "restic’s reply to cat config couldn’t be read"
        } else {
            problem = Self.explain(step.record.outcome, stoppedReason: step.stoppedReason)
        }
        deps.agentLog(
            "Couldn’t read the repository ID of plan \(plan.id.uuidString), so the next backup’s folder listings aren’t "
                + "measured: \(problem)")
    }

    /// Measures restic's cache folder for Diagnostics (hourly at most) in a task of its own, once a backup's record is
    /// committed: never before restic starts, and not holding up the repository's queue. Only the stored number reaches
    /// the status.
    func measureCacheSize() {
        let meter = cacheMeter
        let state = deps.state
        Task.detached(priority: .utility) {
            await meter.measureIfDue()
            if let bytes = await meter.bytes { await state.noteResticCacheBytes(bytes) }
        }
    }

    /// The repository's cache folder now, right before restic starts. Nil without an ID, when the folder can't be read,
    /// and when it is empty or missing: the cache was cleared (macOS purging ~/Library/Caches, or the person clearing
    /// it), so restic downloads the parent snapshot's folder listings again during the backup, and counting them as
    /// stored would flag an ordinary backup. The ID is kept; the next backup, with the cache filled again, is measured.
    func listingsBefore(repositoryID: String?, plan: Plan) -> ListingsBefore? {
        guard let repositoryID else { return nil }
        let folder = CachePacks.dataFolder(cacheDirectory: deps.cacheDirectory, repositoryID: repositoryID)
        guard let packs = CachePacks.list(folder) else {
            deps.agentInfo("Couldn’t list restic’s cache for plan \(plan.id.uuidString) before its backup, so its folder "
                + "listings aren’t measured")
            return nil
        }
        guard !packs.sizes.isEmpty else {
            deps.agentInfo("restic’s cache for plan \(plan.id.uuidString) is empty before its backup (cleared?), so this "
                + "backup’s folder listings aren’t measured")
            return nil
        }
        return ListingsBefore(repositoryID: repositoryID, dataFolder: folder, packs: packs)
    }

    /// What the backup stored of folder listings, once restic has exited and before its record is committed, so the
    /// history read here is still the one from before it. Nil (never 0) for a backup that made no snapshot, one with no
    /// `before`, or when the folder can't be listed again. A folder that gained nothing in a backup whose summary says
    /// it wrote folder listings is the cache of a repository that was at this address before (it kept the old ID): nil
    /// too, and the ID is forgotten so it is read again after this backup.
    func listingsMeasured(
        _ before: ListingsBefore?, outcome: RunOutcome, summary: BackupSummary?, plan: Plan
    ) async -> ListingsMeasurement? {
        guard let before, Self.madeSnapshot(outcome), let summary else { return nil }
        guard let after = CachePacks.list(before.dataFolder) else {
            deps.agentInfo("Couldn’t list restic’s cache for plan \(plan.id.uuidString) after its backup, so its folder "
                + "listings aren’t measured")
            return nil
        }
        let stored = CachePacks.storedBytes(before: before.packs, after: after)
        if stored == 0, summary.treeBlobs > 0 {
            let id = before.repositoryID
            await write(plan.id) { if $0.repositoryID == id { $0.repositoryID = nil } }
            deps.agentInfo(
                "restic’s cache for plan \(plan.id.uuidString) gained nothing in a backup that stored folder listings: the "
                    + "repository may have been replaced, so its ID is read again at the next backup")
            return nil
        }
        guard let history = try? await deps.state.runInputs(plan.id).history else { return nil }
        let isFirstBackup = history.lastSnapshotAt == nil
        let growth = ListingsGrowth.of(
            bytes: stored, isFirstBackup: isFirstBackup, baseline: ListingsGrowth.baseline(history.recent),
            thresholds: deps.listingsThresholds)
        if let growth {
            let usual = growth.usual.map { "the usual is \($0) bytes" } ?? "there are too few earlier backups for a usual size"
            deps.agentLog(
                "The backup of plan \(plan.id.uuidString) stored \(growth.bytes) bytes of folder listings, unusually large "
                    + "for the plan (\(usual)): a folder may be changing on every backup. It still counts as a success")
        }
        return ListingsMeasurement(stored: stored, growth: growth, isFirstBackup: isFirstBackup)
    }

    /// The run log's line for a backup's figure.
    static func listingsLogLine(_ measurement: ListingsMeasurement) -> String {
        "Folder listings stored: \(DisplayFormat.size(measurement.stored, locale: listingsLogLocale))"
    }
}
