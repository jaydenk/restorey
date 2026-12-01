import Foundation
import RestoreyCore

/// One plan's backup, from its pre-run checks to its maintenance.
extension PlanRunner {
    // MARK: Backup

    func backup(planID: UUID, trigger: RunTrigger, handle: RunHandle) async -> RunRecord {
        let startedAt = deps.now()
        guard let plan = try? await deps.state.runInputs(planID).plan else {
            // Unreachable: a plan can't be deleted while it runs. Not recorded: there is no history.
            return RunRecord(
                id: UUID(), planID: planID, operation: .backup, trigger: trigger, startedAt: startedAt,
                endedAt: startedAt,
                outcome: .failed(exitCode: Self.startFailureExitCode, reason: AgentError.unknownPlan.message),
                summary: nil, logFile: "")
        }
        /// Records a run that never reached restic. A failure (`failPing`) sends `/fail` with its reason.
        func refuse(_ outcome: RunOutcome, fda: FDAProbeResult? = nil, failPing: Bool = false) async -> RunRecord {
            let record = RunRecord(
                id: UUID(), planID: planID, operation: .backup, trigger: trigger, startedAt: startedAt,
                endedAt: deps.now(), outcome: outcome, summary: nil, logFile: "")
            await commit(record, plan: plan, fda: fda)
            if failPing, case .failed(_, let reason) = outcome,
                let ping = pingAtEnd(outcome: outcome, logTail: [reason], redactor: redactor(for: plan))
            {
                queuePing(ping, planID: planID)
            }
            return record
        }
        func failed(_ reason: String) -> RunOutcome { .failed(exitCode: Self.startFailureExitCode, reason: reason) }

        switch Self.refusal(plan) {
        case .invalidPlan(let errors)?:
            return await refuse(failed(AgentError.invalidPlan(errors).message), failPing: true)
        case let refusal?:
            // No recovery kit yet: the plan isn't set up, so the check-in isn't told anything.
            return await refuse(failed(refusal.message))
        case nil:
            break
        }
        var environment = await deps.preflightEnvironment()
        environment.networkSettings = await deps.state.networkSettings
        switch await checkedPreflight(plan, environment) {
        case .skip(let reason): return await refuse(.skipped(reason))
        case .fail(let message): return await refuse(failed(message), failPing: true)
        case .run: break
        }
        let fda = deps.fdaProbe()
        await deps.state.noteFullDiskAccess(fda)
        if fda == .missing { return await refuse(failed(Self.fullDiskAccessMissing), fda: fda, failPing: true) }
        if let intent = handle.intent { return await refuse(intent.outcome, fda: fda) }

        switch prepare(plan) {
        case .failed(let outcome, let reason, let redactor):
            let record = RunRecord(
                id: UUID(), planID: planID, operation: .backup, trigger: trigger, startedAt: startedAt,
                endedAt: deps.now(), outcome: outcome, summary: nil, logFile: "")
            await commit(record, plan: plan, fda: fda, stoppedReason: reason)
            queueEndPing(StepResult(record: record, stoppedReason: reason, tail: [reason]), redactor: redactor)
            return record
        case .ready(let session):
            return await deps.queues.run(repository: session.key) { [self] in
                await backupSlot(session: session, trigger: trigger, handle: handle, fda: fda, startedAt: startedAt)
            }.record
        }
    }

    /// `preflight`, off this actor. Its checks ask the file system about each source (`fileExists`, `isMountPoint`),
    /// and a network volume that has stopped answering can hold such a call for good. Made here they would hold the
    /// runner itself, and with it every plan's runs, pauses and cancels. So they run on a thread of their own
    /// (`OwnThread`) against `deps.preflightDeadline`, one outstanding per plan (`preflightGates`). When the answer
    /// doesn't come in time, or an earlier check of this plan is still stuck, the backup fails with
    /// `diskNotAnswering` (restic would only have hung on the same volume) and is tried again at its next time.
    func checkedPreflight(_ plan: Plan, _ environment: PreflightEnvironment) async -> PreflightResult {
        let gate = preflightGates[plan.id] ?? OneOutstandingGate()
        preflightGates[plan.id] = gate
        let end = ContinuousClock.now.advanced(by: .seconds(deps.preflightDeadline))
        guard await gate.enter(until: end) else { return .fail(Self.diskNotAnswering) }
        let remaining = max(0, ContinuousClock.now.duration(to: end) / .seconds(1))
        let result: PreflightResult? = await OwnThread.run(
            named: "Restorey pre-run checks", qualityOfService: .utility, deadline: remaining, orElse: nil
        ) {
            let result = preflight(plan: plan, env: environment)
            // Only when the checks have really returned: ones abandoned at the deadline keep the gate until then.
            gate.leave()
            return result
        }
        return result ?? .fail(Self.diskNotAnswering)
    }

    /// The backup's success or `/fail` ping (none for a pause, cancel or lock).
    private func queueEndPing(_ result: StepResult, redactor: Redactor) {
        if let ping = pingAtEnd(record: result.record, logTail: result.tail, redactor: redactor) {
            queuePing(ping, planID: result.record.planID)
        }
    }

    /// The backup and its maintenance, in one turn of the repository's queue. The backup's end ping is
    /// queued as soon as its record is committed, before any maintenance (Ruling R37): it reports the
    /// backup, and a slow or failing check must neither delay nor change it. Before each step, an agent
    /// winding down stops (Ruling R55): before the backup, it records it `.skipped(.agentUpdating)`. The "Backing up"
    /// and "Backed up" notifications are queued right before restic starts and once its record is committed
    /// (AgentState+Events.swift), never for a backup skipped before it starts. However the turn ends, restic's cache is
    /// measured for Diagnostics once it has (`measureCacheSize`), after any prune, which is what shrinks it.
    private func backupSlot(
        session: RunSession, trigger: RunTrigger, handle: RunHandle, fda: FDAProbeResult, startedAt: Date
    ) async -> StepResult {
        var pruned = false
        defer { measureCacheSize(afterPrune: pruned) }
        let plan = session.plan
        /// A backup that never started because the agent is winding down: stopped by the system when
        /// that is why (Ruling R67), otherwise skipped for the update.
        func skippedForUpdate() async -> StepResult {
            let outcome: RunOutcome = handle.intent == .systemStop ? .stoppedBySystem : .skipped(.agentUpdating)
            let record = RunRecord(
                id: UUID(), planID: plan.id, operation: .backup, trigger: trigger, startedAt: startedAt,
                endedAt: deps.now(), outcome: outcome, summary: nil, logFile: "")
            await commit(record, plan: plan, fda: fda)
            return StepResult(record: record, stoppedReason: nil, tail: [])
        }
        if needsUnlock.contains(session.key) {
            if await isWindingDown() { return await skippedForUpdate() }
            let unlock = await runStep(.unlock, trigger: trigger, session: session, handle: handle)
            await commit(unlock.record, plan: plan)
        }

        // Written first, so the check for winding down still comes right before restic starts.
        let marked = markedItemFiles(plan: plan)
        if await isWindingDown() {
            removeMarkedItemFiles(marked)
            return await skippedForUpdate()
        }
        var backupSession = session
        // restic skips the items apps mark as not for backup as it walks, keeps the plan's "Back up anyway" entries and
        // reports each item it skipped (`MarkedNotForBackup`); `runStep` reads the report back for the record's count.
        backupSession.context.markedKeepFile = marked?.keep
        backupSession.context.markedReportFile = marked?.report
        // With a complete backup to go by, restic's scanner (a second walk of every folder, only for the totals) is
        // left out and the progress is measured against what that backup held.
        backupSession.context.backupEstimate = await backupEstimate(plan)
        // Queued, not awaited: the notification centre never holds restic up.
        await deps.state.noteBackupStarted(plan, at: deps.now())
        // Listed as late as can be before restic starts: what the folder gains from here is what the backup stored. The
        // repository's ID names the folder; without one (it is read after a backup) nothing is measured.
        let repositoryID = try? await deps.state.runInputs(plan.id).history.repositoryID
        let listings = listingsBefore(repositoryID: repositoryID, plan: plan)
        var backup = await runStep(
            .backup, trigger: trigger, session: backupSession, handle: handle, progress: true, listings: listings)
        // restic has exited (or never started), however the step ended: success, failure, a cancel, a pause or the
        // system stopping the agent (which waits for the run to end before it exits).
        removeMarkedItemFiles(marked)
        handle.backupStepEnded()
        backup.record.cloudOnlySkipped = await countCloudOnly(after: backup.record, plan: plan)
        // Read before this record replaces it as the plan's last backup.
        let before = try? await deps.state.runInputs(plan.id).history
        let previousBackup = before?.lastBackupRecord
        // A warning that holds less than half of the last complete backup is incomplete, not a success (`BackupShrink`).
        backup.record.shrink = BackupShrink.of(
            outcome: backup.record.outcome, summary: backup.record.summary,
            unreadable: backup.record.unreadableItems?.map(\.path) ?? [], baseline: before?.completeBackup)
        if let shrink = backup.record.shrink {
            deps.agentLog(
                "The backup of plan \(plan.id.uuidString) couldn’t read everything and holds \(shrink.files) files "
                    + "(\(shrink.bytes) bytes) where the last complete one held \(shrink.previousFiles) "
                    + "(\(shrink.previousBytes) bytes): a folder may be missing or unreadable. It doesn’t count as a "
                    + "success, and old snapshots are kept until a backup reads everything again")
        }
        await commit(backup.record, plan: plan, fda: fda, stoppedReason: backup.stoppedReason)
        queueEndPing(backup, redactor: session.redactor)
        await deps.state.noteBackupEnded(plan, record: backup.record)

        guard handle.intent == nil, let history = try? await deps.state.runInputs(plan.id).history else {
            return backup
        }
        // The repository's ID, for measuring the folder listings of the backups after this one: read once a backup has
        // shown the repository opens (a snapshot, or unchanged), after its record and ping, and not once winding down.
        if history.repositoryID == nil, Self.savedData(backup.record.outcome), !(await isWindingDown()) {
            await readRepositoryIDForListings(session: session, handle: handle, trigger: trigger)
        }
        // Setup's confirmed removal of the snapshots from before adoption waits for a backup that succeeded (Task 14b):
        // `.success` or `.unchanged`, not a `.warning` that left files out, which would take the newest retention
        // buckets in their timeline. It comes first, so a prune due now frees their space. Stopped (a lock held
        // elsewhere, an interruption, an update) it and the maintenance wait for the next backup; a preview that failed
        // leaves the choice for the next backup but the maintenance goes on (final review I2).
        if let pending = history.pendingEarlierRemoval, Self.succeededFully(backup.record.outcome), !(await isWindingDown()),
            !(await runPendingEarlierRemoval(pending, session: session, handle: handle, trigger: trigger))
        {
            return backup
        }
        // A backup that couldn't read many more files than the last holds back the tidy it would have followed with
        // (and the prune after it). The skip is its own record, so the History list and the Overview can say why.
        let heldBack = Self.forgetHeldBack(
            after: backup.record.outcome, previousBackup: previousBackup, shrink: backup.record.shrink)
        if let reason = heldBack,
            Self.maintenance(plan: plan, history: history, after: backup.record.outcome, now: deps.now())
                .contains(.forget(dryRun: false))
        {
            let at = deps.now()
            await commit(
                RunRecord(
                    id: UUID(), planID: plan.id, operation: .forget(dryRun: false), trigger: trigger, startedAt: at,
                    endedAt: at, outcome: .skipped(reason), summary: nil, logFile: ""),
                plan: plan)
        }
        var steps = Self.maintenance(
            plan: plan, history: history, after: backup.record.outcome, now: deps.now(), forgetHeld: heldBack != nil)
        while !steps.isEmpty {
            let op = steps.removeFirst()
            // Not started while winding down: the next agent runs it at its next backup.
            guard handle.intent == nil, !(await isWindingDown()) else { break }
            let step = await runStep(op, trigger: trigger, session: session, handle: handle)
            await commit(step.record, plan: plan)
            if op == .prune { pruned = true }
            // A tidy-up stopped by a snapshot restic can't load (restic 0.20.0): the prune waits, and the check runs now,
            // due or not, so its report names the damaged file and the "check failed" alert holds the tidy-ups until a
            // check passes (`maintenance`). Said plainly, as the owner chose; nothing is removed for the user.
            if op == .forget(dryRun: false), step.unreadableSnapshot != nil {
                steps = [.check]
                continue
            }
            var outcome = step.record.outcome
            // The size changes mostly when a prune frees space, so it is measured then (Ruling P2-9).
            if op == .prune, case .success = outcome, handle.intent == nil, !(await isWindingDown()) {
                outcome = await measureRepository(session: session, trigger: trigger, handle: handle)
            }
            switch outcome {
            case .paused, .cancelled, .locked, .stoppedBySystem:
                // Interrupted, or another client holds the lock: try the rest at the next backup.
                return backup
            default:
                continue
            }
        }
        return backup
    }

    /// The cloud-only files `--exclude-cloud-files` skipped, counted after a backup restic finished with a snapshot
    /// (`success` with a snapshot, or `warning`; `unchanged` made none but the files are still skipped). Information
    /// only: nil for any other run, and when the count gives up, which is logged at INFO. It runs on a background
    /// thread and is bounded, so it never blocks or fails the run (Task 15b).
    ///
    /// One walk at a time (`cloudOnlyWalkGate`): a count that finds another plan's walk running waits for it within
    /// its own deadline, and one that finds a walk still stuck past its deadline doesn't walk at all (nil, logged once
    /// per episode), so a wedged File Provider holds one thread, not one per backup.
    private func countCloudOnly(after record: RunRecord, plan: Plan) async -> CloudOnlyCount? {
        guard Self.savedData(record.outcome) else { return nil }
        let count = deps.cloudOnlySkipped
        let (sources, exclusions) = (plan.sources, plan.exclusions)
        let end = ContinuousClock.now.advanced(by: .seconds(deps.cloudOnlyDeadline))
        let gate = cloudOnlyWalkGate
        guard await gate.enter(until: end) else {
            if !loggedStuckWalk {
                loggedStuckWalk = true
                deps.agentInfo(
                    "Not counting cloud-only files for plan \(plan.id.uuidString): an earlier count is still waiting "
                        + "for the file system to answer")
            }
            return nil
        }
        loggedStuckWalk = false
        let remaining = max(0, ContinuousClock.now.duration(to: end) / .seconds(1))
        // On a thread of its own, neither a Swift concurrency one nor a GCD global queue's (task 18): the walk blocks in
        // system calls, and a deadline on a global queue waited for a free thread. The first of the walk and the
        // deadline decides; a walk that finishes later is ignored and touches nothing but its own locals.
        let result: CloudOnlyCounter.Result? = await OwnThread.run(
            named: "Restorey cloud-only count", qualityOfService: .utility, deadline: remaining, orElse: .gaveUp
        ) {
            let result = count(sources, exclusions)
            // Only when the walk has really returned: a walk abandoned at the deadline keeps the gate until then.
            gate.leave()
            return result
        }
        switch result {
        case .counted(let counted): return counted
        case .gaveUp:
            deps.agentInfo("Gave up counting cloud-only files for plan \(plan.id.uuidString): too many files or too slow")
            return nil
        case nil: return nil
        }
    }

    /// True for a backup restic finished with a snapshot (`success` with one, or `warning`), or found unchanged (no
    /// snapshot, but its exclusions applied all the same): the runs whose skipped-item counts are recorded.
    static func savedData(_ outcome: RunOutcome) -> Bool {
        switch outcome {
        case .success(snapshotID: .some), .unchanged, .warning: true
        default: false
        }
    }

    /// The two files restic is given for the items apps mark as not for backup (spec 2026-11-27-marked-items-in-restic):
    /// `<plan id>-keep`, the plan's "Back up anyway" entries (`MarkedNotForBackup.keepFileData`), and an empty
    /// `<plan id>-report`, which restic appends each item it skips to but never creates. Both are written 0600 in
    /// `notForBackupDirectory` (0700), and removed once restic has finished (`removeMarkedItemFiles`). Nil when the
    /// plan backs those items up, or when a file can't be written (logged at ERROR): restic is then told nothing, so
    /// the items are backed up, the safe direction.
    private func markedItemFiles(plan: Plan) -> (keep: URL, report: URL)? {
        guard plan.skipsItemsMarkedNotForBackup else { return nil }
        let id = plan.id.uuidString
        let folder = deps.notForBackupDirectory
        let files = (
            keep: folder.appendingPathComponent("\(id)-keep", isDirectory: false),
            report: folder.appendingPathComponent("\(id)-report", isDirectory: false))
        do {
            try FileManager.default.createDirectory(
                at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try PrivateFile.write(
                MarkedNotForBackup.keepFileData(plan.backUpAnyway), to: files.keep,
                what: "the list of items to back up anyway")
            try PrivateFile.write(Data(), to: files.report, what: "the report of items marked not for backup")
        } catch {
            removeMarkedItemFiles(files)
            deps.agentLog("\(error), so this backup of plan \(id) includes the items apps mark as not for backup")
            return nil
        }
        return files
    }

    private func removeMarkedItemFiles(_ files: (keep: URL, report: URL)?) {
        guard let files else { return }
        try? FileManager.default.removeItem(at: files.keep)
        try? FileManager.default.removeItem(at: files.report)
    }

    /// The items restic reported skipping because apps mark them as not for backup, read from `report` after a backup
    /// restic finished with a snapshot or found unchanged (`savedData`): restic appended each one it skipped, the
    /// top-most only, as a skipped folder's contents are never reached. Nil when restic wasn't given the files, for
    /// any other outcome (a backup that stopped partway reports only part of what it would have skipped), and when
    /// the report can't be read (logged at ERROR).
    func markedItemsSkipped(report: URL?, outcome: RunOutcome, plan: Plan) -> [String]? {
        guard let report, Self.savedData(outcome) else { return nil }
        do {
            return MarkedNotForBackup.reportedPaths(try Data(contentsOf: report))
        } catch {
            deps.agentLog(
                "Couldn’t read restic’s report of the items apps mark as not for backup for plan "
                    + "\(plan.id.uuidString), so this backup doesn’t count them: \(error.localizedDescription)")
            return nil
        }
    }

    /// `restic stats --mode raw-data`, recorded, and its total kept as the plan's repository size with the
    /// time it was measured (Ruling P2-9). Runs inside the caller's turn of the repository's queue. A failure
    /// fails nothing else and raises no alert (only backups and checks do): the size measured before stays,
    /// and the reason goes to `agent.log`. Returns the step's outcome, so an interrupted one stops what follows.
    func measureRepository(session: RunSession, trigger: RunTrigger, handle: RunHandle) async -> RunOutcome {
        let plan = session.plan
        let collector = LineCollector(matching: StatsSummary.isStats)
        let step = await runStep(.stats, trigger: trigger, session: session, handle: handle, collector: collector)
        await commit(step.record, plan: plan)
        let problem: String
        switch step.record.outcome {
        case .success:
            do {
                let stats = try StatsSummary.parse(collector.last ?? "")
                let size = RepositorySize(bytes: stats.totalSize, measuredAt: step.record.endedAt)
                await write(plan.id) { $0.repositorySize = size }
                return step.record.outcome
            } catch {
                problem = "restic’s stats reply couldn’t be read"
            }
        case let outcome:
            problem = Self.explain(outcome, stoppedReason: step.stoppedReason)
        }
        deps.agentLog(
            "Couldn't measure the repository size for plan \(plan.id.uuidString), so the last size measured is kept: \(problem)")
        return step.record.outcome
    }

    /// What the last complete backup held, for a backup's estimate (`ResticContext.backupEstimate`): nil before the first,
    /// or when it held nothing to measure against.
    func backupEstimate(_ plan: Plan) async -> BackupSize? {
        guard let last = try? await deps.state.runInputs(plan.id).history.completeBackup, last.files > 0, last.bytes > 0
        else { return nil }
        return last
    }

    /// What a backup's context gets from the disk: where a link to the plan's local repository leads and the other file
    /// systems mounted inside its folders, each left out. Copy as restic Command asks the same, `quietly`: a file system
    /// that doesn't answer then leaves no line in the agent log, which is about backups.
    func addFolderLookUps(to context: inout ResticContext, plan: Plan, quietly: Bool = false) async {
        context.repositoryLinkTarget = await repositoryLinkTarget(plan, quietly: quietly)
        context.otherFileSystemMountPoints = await otherFileSystemMountPoints(plan, quietly: quietly)
    }

    /// Where a link to the plan's local repository leads, for its exclusion. Following it reads the disk, which a volume
    /// that doesn't answer can hold up for good, so it goes through `deps.linkResolver` (final review round 2). Nil for
    /// a repository that isn't a local folder, or when the answer didn't come in time: the backup then excludes the
    /// path as given only.
    func repositoryLinkTarget(_ plan: Plan, quietly: Bool = false) async -> String? {
        guard let repositoryPath = plan.repository.localFolderPath else { return nil }
        guard let target = await deps.linkResolver.resolve([repositoryPath])?.first else {
            if !quietly, !loggedStuckLinkCheck {
                loggedStuckLinkCheck = true
                deps.agentInfo("Couldn’t find out where the repository folder of plan \(plan.id.uuidString) leads: the file "
                    + "system didn’t answer, so only the folder as given is left out of this backup (not logged again "
                    + "until a check answers)")
            }
            return nil
        }
        if !quietly { loggedStuckLinkCheck = false }
        return target
    }

    /// The other file systems mounted inside the plan's folders, for a backup with one file system on (`OtherFileSystems`).
    /// Finding them reads the disk, so it goes through `deps.linkResolver` like the repository's link. Empty with one
    /// file system off (restic then backs up what is inside them), or when the answer didn't come in time: the backup
    /// then runs as before this fix, with restic keeping the mount-point folders.
    func otherFileSystemMountPoints(_ plan: Plan, quietly: Bool = false) async -> [String] {
        guard plan.oneFileSystem else { return [] }
        let (sources, find) = (plan.sources, deps.otherFileSystems)
        guard let found = await deps.linkResolver.look({ _ in find(sources) }) else {
            if !quietly {
                deps.agentInfo("Couldn’t list the other file systems mounted inside the folders of plan \(plan.id.uuidString): "
                    + "the file system didn’t answer, so restic keeps their mount-point folders in this backup")
            }
            return []
        }
        return found
    }
}
