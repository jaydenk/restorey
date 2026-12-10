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

    /// Measures restic's cache folder for Diagnostics in a task of its own: once when the agent starts, after recovery
    /// (`recover`), and at the end of each backup's turn of the repository's queue, after its maintenance, whichever
    /// way the turn ends (`backupSlot`). Never on the status path, and never holding up a backup's restic or the
    /// queue. Hourly at most, except when `force` says so: after a turn in which a prune ran, which is what shrinks the
    /// cache, and after a clear (`clearResticCache`), so the figure is taken then however recent the last one is. Only
    /// the stored number reaches the status.
    func measureCacheSize(force: Bool = false) {
        let meter = cacheMeter
        let state = deps.state
        let previous = cacheMeasurement
        cacheMeasurement = Task.detached(priority: .utility) {
            await previous?.value
            await meter.measureIfDue(force: force)
            if let bytes = await meter.bytes { await state.noteResticCacheBytes(bytes) }
        }
    }

    /// Settings' "Clear…" (release design, "Clear restic's cache"): empties restic's cache folder, never the folder
    /// itself (`CacheClear`), then measures it again and logs what was freed. Throws `cacheBusy` while restic runs or
    /// waits to run for any repository: the clear happens inside `RepositoryQueues.runExclusively`, which takes it only
    /// when no repository has a turn queued or running and holds every queue until it ends, in one step, so no backup
    /// can start in between. Every restic the runner starts runs inside such a turn; inside the hold the clear also refuses
    /// when `SupervisedProcesses` still has a live restic, for restic started any other way. An upload speed test runs
    /// `networkQuality`, never restic, so one in flight doesn't refuse it. An entry that can't be removed fails the call
    /// with its name (`CacheClear.Incomplete`), having removed the rest and measured again; the agent log then says what
    /// was freed and how many items stayed.
    ///
    /// restic outside the queues (Restore Files' reads of a backup's contents and its lists of backups) is dealt with
    /// inside the hold, once no queue has a turn: from then until the clear ends neither starts (`waitForCacheClear`;
    /// a window's read waits and then reads). A list being fetched refuses the clear with its own sentence
    /// (`cacheBusyListing`). A read under way is stopped, not a reason to refuse (its listings go too), and only then:
    /// a clear refused for a turn in a queue leaves it alone.
    public func clearResticCache() async throws {
        // Nil: a repository has a turn queued or running.
        let outcome = await deps.queues.runExclusively { [self] () async -> Result<Result<Int64, any Error>, AgentError> in
            await clearInHold()
        }
        guard let outcome else { throw AgentError.cacheBusy }
        let cleared = try outcome.get()
        measureCacheSize(force: true)
        await cacheSizeMeasured()
        switch cleared {
        case .success(let freed):
            deps.agentInfo("Cleared restic’s cache: freed \(DisplayFormat.size(freed, locale: Self.listingsLogLocale))")
        case .failure(let error):
            if let incomplete = error as? CacheClear.Incomplete {
                let count = incomplete.paths.count
                let freed = DisplayFormat.size(incomplete.freed, locale: Self.listingsLogLocale)
                deps.agentLog(
                    "Cleared part of restic’s cache: freed \(freed); \(count) \(count == 1 ? "item" : "items") couldn’t be removed")
            }
            // The sentence itself is logged with the refusal by the XPC service (`respond`).
            throw AgentError.operationFailed("\(error)")
        }
    }

    /// The clear, inside `runExclusively`'s hold of every queue: the refusal, or how the clear went.
    private func clearInHold() async -> Result<Result<Int64, any Error>, AgentError> {
        cacheClearing = true
        defer {
            cacheClearing = false
            let waiters = cacheClearWaiters
            cacheClearWaiters.removeAll()
            for waiter in waiters { waiter.resume() }
        }
        guard snapshotListHandles.isEmpty else { return .failure(.cacheBusyListing) }
        await stopAllIndexing()
        // restic started any other way.
        guard await deps.supervisor.all().isEmpty else { return .failure(.cacheBusy) }
        let directory = deps.cacheDirectory
        let caches = cachesRoot
        return .success(await OwnThread.run(named: "restorey.cache-clear", qualityOfService: .utility) {
            IndexStore.clear(caches: caches)
            return Result { try CacheClear.clear(directory) }
        })
    }

    /// Returns once no Clear is going ahead. No suspension follows its return, so a caller that registers its work
    /// straight after is seen by the next clear.
    func waitForCacheClear() async {
        while cacheClearing { await withCheckedContinuation { cacheClearWaiters.append($0) } }
    }

    /// Waits for the cache measurements started so far to reach the state.
    func cacheSizeMeasured() async {
        await cacheMeasurement?.value
    }

    /// The repository's cache folder now, right before restic starts. Nil without an ID, and when the folder can't be
    /// read. An empty or missing folder is kept: `listingsMeasured` gives it no figure, but lists it again after the
    /// backup.
    func listingsBefore(repositoryID: String?, plan: Plan) -> ListingsBefore? {
        guard let repositoryID else { return nil }
        let folder = CachePacks.dataFolder(cacheDirectory: deps.cacheDirectory, repositoryID: repositoryID)
        guard let packs = CachePacks.list(folder) else {
            deps.agentInfo("Couldn’t list restic’s cache for plan \(plan.id.uuidString) before its backup, so its folder "
                + "listings aren’t measured")
            return nil
        }
        return ListingsBefore(repositoryID: repositoryID, dataFolder: folder, packs: packs)
    }

    /// What the backup stored of folder listings, once restic has exited and before its record is committed, so the
    /// history read here is still the one from before it. Nil (never 0) for a backup that made no snapshot, one with no
    /// `before`, or when the folder can't be listed again.
    ///
    /// A folder that was empty or missing before the backup gives nil too: the cache was cleared (macOS purging
    /// ~/Library/Caches, or the person clearing it), so restic downloads the parent snapshot's folder listings again
    /// during the backup, and counting them as stored would flag an ordinary backup. The ID is kept, and the next
    /// backup, with the cache filled again, is measured.
    ///
    /// A folder that gained nothing in a backup whose summary says it wrote folder listings, whether it had packs before
    /// or none, isn't the one restic writes: the cache of a repository that was at this address before (it kept the old
    /// ID). Nil, and the ID is forgotten, so it is read again after this backup and the check doesn't go quiet for good.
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
        guard !before.packs.sizes.isEmpty else {
            deps.agentInfo("restic’s cache for plan \(plan.id.uuidString) was empty before its backup (cleared?), so this "
                + "backup’s folder listings aren’t measured")
            return nil
        }
        guard let history = try? await deps.state.runInputs(plan.id).history else { return nil }
        // Measuring starts only after a backup that saved data (the ID is read then), so a measured backup is never the
        // plan's first as things stand. Kept as a guard: the rule must never flag, or take into its baseline, the backup
        // that stored the whole tree, whatever changes in when the ID is read.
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
