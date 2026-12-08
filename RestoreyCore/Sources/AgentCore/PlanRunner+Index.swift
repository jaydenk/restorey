import Foundation
import RestoreyCore
import Synchronization

/// Reading a backup's contents into its index (design of 8 Dec 2026, browsing): `restic ls --no-lock <id>`, streamed
/// straight into a compact compressed file (`SnapshotIndex`) that the Restore Files window opens by itself.
///
/// - Outside the repository's queue, like the list of backups: it reads only and takes no lock, so it runs beside a
///   backup or a restore. About fifty seconds for a home folder on B2, once per backup; the file is kept.
/// - One read at a time across the agent. The window's request comes first: it stops a read the "keep new backups
///   ready" setting started for another backup, and that one is read afterwards. Closing the window stops only the
///   window's read.
/// - Not a run of the plan and never recorded. Registered with the state while restic runs, so a drain waits for it
///   and a delete of the plan stops it; the plan's listings go with the plan.
/// - The file is whole or absent: written under a temporary name and renamed only when restic exited 0.
extension PlanRunner {
    public enum IndexRequester: Sendable, Equatable {
        /// The Restore Files window, for the backup chosen in it.
        case window
        /// "Keep new backups ready to browse", after a backup.
        case setting
    }

    struct IndexRead {
        var request: IndexRequest
        /// Whose read it is to stop: a window's that joins a read the setting started takes it over.
        var requester: IndexRequester
        /// The setting wants this backup read too, so a window that stops or closes puts it back in the queue.
        var wantedBySetting: Bool
        var handle: RunHandle
        /// Clears `indexRead` itself before it ends, so whoever sees it finished finds the slot free.
        var task: Task<Result<Void, AgentError>, Never>
    }

    var cachesRoot: URL { deps.cacheDirectory.deletingLastPathComponent() }

    /// Returns once the backup's index file is in place: at once when it already is, and otherwise when restic has
    /// listed the backup. Throws the sentence for why it couldn't be, or was stopped.
    public func indexSnapshot(_ request: IndexRequest, for requester: IndexRequester) async throws {
        guard SnapshotEntry.isValidID(request.snapshotID) else {
            throw AgentError.invalidRequest("That isn’t a backup’s ID.")
        }
        await recovery?.value
        try await deps.state.requireRunnable(request.planID)
        let caches = cachesRoot
        let (planID, snapshotID) = (request.planID, request.snapshotID)
        // A listing already here is used as it is, once it has been checked: a damaged one is read again.
        let ready = await RestoreFolder.offActor { () -> Bool in
            guard let url = IndexStore.existing(caches: caches, planID: planID, snapshotID: snapshotID) else { return false }
            if IndexStore.isWhole(url, snapshotID: snapshotID) { return true }
            try? FileManager.default.removeItem(at: url)
            return false
        }
        if ready { return }

        // A window closed while its request waited for another read to end: its own read then doesn't start.
        let windowCancelsBefore = windowCancels
        if requester == .window { windowRequestsWaiting += 1 }
        while true {
            if requester == .setting, windowRequestsWaiting > 0 {
                // A window is waiting for the slot: this backup goes back to the front, to be read after the window's.
                requeueForSetting(request)
                return
            }
            guard let current = indexRead else { break }
            if current.request.planID == planID, current.request.snapshotID == snapshotID {
                // The same backup is being read: this request is answered by that read.
                if requester == .window {
                    indexRead?.requester = .window
                    windowRequestsWaiting -= 1
                } else {
                    indexRead?.wantedBySetting = true
                }
                return try await current.task.value.get()
            }
            if requester == .window {
                // The window comes first. A read the setting wanted is put back to be read afterwards; another window's
                // is dropped (that window has moved on to this backup).
                if current.wantedBySetting { requeueForSetting(current.request) }
                await stop(current)
            }
            // The read clears `indexRead` before its task ends, so this never finds the same finished read again.
            _ = await current.task.value
        }
        if requester == .window {
            windowRequestsWaiting -= 1
            guard windowCancels == windowCancelsBefore else {
                startNextSettingIndex()
                throw AgentError.operationFailed("Restorey stopped reading this backup’s contents.")
            }
        }
        let handle = RunHandle()
        let task = Task { () -> Result<Void, AgentError> in
            let result = await readIndex(request, handle: handle)
            if indexRead?.handle === handle { indexRead = nil }
            startNextSettingIndex()
            return result
        }
        indexRead = IndexRead(
            request: request, requester: requester, wantedBySetting: requester == .setting, handle: handle, task: task)
        try await task.value.get()
    }

    /// Stops the read in progress when `requester` asked for it; another's is left alone. A read the setting wants too
    /// is handed back to it rather than stopped.
    public func cancelIndexing(for requester: IndexRequester) async {
        if requester == .window { windowCancels &+= 1 }
        guard let current = indexRead, current.requester == requester else { return }
        if requester == .window, current.wantedBySetting {
            indexRead?.requester = .setting
            return
        }
        await stop(current)
    }

    private func stop(_ read: IndexRead) async {
        guard let process = read.handle.request(.cancel) else { return }
        await process.interrupt(.cancel, killAfter: deps.interruptGracePeriod)
    }

    /// Stops any read and forgets the ones waiting, then waits for the read to end. For Clear.
    func stopAllIndexing() async {
        settingIndexQueue.removeAll()
        guard let current = indexRead else { return }
        await stop(current)
        _ = await current.task.value
    }

    // MARK: The setting's reads

    /// Queues a backup to be read ahead for "Keep new backups ready to browse" and returns at once.
    public func queueIndex(_ request: IndexRequest) {
        guard !settingIndexQueue.contains(request) else { return }
        settingIndexQueue.append(request)
        startNextSettingIndex()
    }

    private func requeueForSetting(_ request: IndexRequest) {
        settingIndexQueue.removeAll { $0 == request }
        settingIndexQueue.insert(request, at: 0)
    }

    /// Starts working through the setting's queue when nothing is being read and no window is waiting to read; the end
    /// of every read calls this again.
    private func startNextSettingIndex() {
        guard indexRead == nil, windowRequestsWaiting == 0, settingIndexTask == nil, !settingIndexQueue.isEmpty else { return }
        settingIndexTask = Task {
            while indexRead == nil, windowRequestsWaiting == 0, !settingIndexQueue.isEmpty {
                let next = settingIndexQueue.removeFirst()
                do {
                    try await indexSnapshot(next, for: .setting)
                } catch {
                    // Read when browsed instead. A read the window displaced is back in the queue already.
                    let message = (error as? AgentError)?.message ?? "\(error)"
                    deps.agentLog("Didn't read ahead the contents of a backup of plan \(next.planID.uuidString): \(message)")
                }
            }
            settingIndexTask = nil
            // One put back while this loop was ending.
            startNextSettingIndex()
        }
    }

    /// Waits until nothing is queued or being read for the setting. For tests.
    func settingIndexesFinished() async {
        while true {
            if let task = settingIndexTask {
                await task.value
            } else if let current = indexRead {
                _ = await current.task.value
            } else if windowRequestsWaiting == 0, settingIndexQueue.isEmpty {
                return
            } else {
                // Queued with nothing under way: the end of a read starts it, and so does this.
                startNextSettingIndex()
                await Task.yield()
            }
        }
    }

    /// Removes a deleted plan's listings and forgets its queued reads. `AgentState.deletePlan` is the way in.
    func removeListings(planID: UUID) async {
        settingIndexQueue.removeAll { $0.planID == planID }
        let caches = cachesRoot
        await RestoreFolder.offActor { IndexStore.remove(caches: caches, planID: planID) }
    }

    // MARK: One read

    private func readIndex(_ request: IndexRequest, handle: RunHandle) async -> Result<Void, AgentError> {
        let planID = request.planID
        measurementHandles[planID, default: []].append(handle)
        defer { measurementEnded(planID: planID, handle: handle) }
        let session: RunSession
        switch await actionSession(planID: planID) {
        case .failure(let error): return .failure(error)
        case .success(let ready): session = ready
        }
        guard !(await isWindingDown()) else { return .failure(.draining) }
        do {
            try await deps.state.beginMeasurement(planID: planID)
        } catch {
            return .failure((error as? AgentError) ?? .unknownPlan)
        }
        await deps.state.setIndexing(IndexProgress(planID: planID, snapshotID: request.snapshotID, read: 0, expected: request.itemCount))
        let result = await listIntoIndex(request, session: session, handle: handle)
        await deps.state.setIndexing(nil)
        await deps.state.endMeasurement(planID: planID)
        return result
    }

    private func listIntoIndex(_ request: IndexRequest, session: RunSession, handle: RunHandle) async -> Result<Void, AgentError> {
        let caches = cachesRoot
        let final = SnapshotIndex.url(caches: caches, planID: request.planID, snapshotID: request.snapshotID)
        let snapshotID = request.snapshotID
        let state = deps.state
        let (planID, expected) = (request.planID, request.itemCount)
        let opened = await RestoreFolder.offActor { () -> IndexSink? in
            guard let writer = try? SnapshotIndexWriter(snapshotID: snapshotID, partial: final.appendingPathExtension("partial"))
            else { return nil }
            return IndexSink(writer: writer) { read in
                Task { await state.updateIndexing(IndexProgress(planID: planID, snapshotID: snapshotID, read: read, expected: expected)) }
            }
        }
        guard let sink = opened else {
            return .failure(.operationFailed("Restorey couldn’t make a file to keep this backup’s contents in."))
        }
        let step = await runStep(
            .listContents(snapshotID: snapshotID), trigger: .manual, session: session, handle: handle, recorded: false,
            rawStandardOutput: { sink.consume($0) })
        let outcome = step.record.outcome
        let finished = await RestoreFolder.offActor { () -> Bool in
            // The end mark goes on only when restic listed the whole backup and every line was kept.
            guard case .success = outcome, !sink.failed else {
                sink.abandon()
                return false
            }
            guard sink.finish(renamingTo: final) else { return false }
            IndexStore.prune(caches: caches, planID: planID, keeping: nil, limitBytes: IndexStore.limitBytes)
            return true
        }
        measureCacheSize(force: true)
        if finished { return .success(()) }
        guard case .success = outcome else {
            return .failure(.operationFailed(
                "Restorey couldn’t read this backup’s contents: \(Self.explain(outcome, stoppedReason: step.stoppedReason))"))
        }
        return .failure(.operationFailed("Restorey couldn’t keep this backup’s contents on disk."))
    }
}

/// Takes restic's `ls` lines on the drain thread and writes each entry to the index. One thread at a time: the drain
/// while restic runs, then whoever finishes or abandons it once restic has ended.
final class IndexSink: @unchecked Sendable {
    private let writer: SnapshotIndexWriter
    private let progress: @Sendable (Int) -> Void
    private var read = 0
    private(set) var failed = false

    /// How often progress is reported, in entries.
    static let reportEvery = 20_000

    init(writer: SnapshotIndexWriter, progress: @escaping @Sendable (Int) -> Void) {
        self.writer = writer
        self.progress = progress
    }

    func consume(_ line: ArraySlice<UInt8>) {
        guard !failed, let entry = LsNode.entry(fromLine: line) else { return }
        do {
            try writer.append(entry)
            read += 1
            if read % Self.reportEvery == 0 { progress(read) }
        } catch {
            failed = true
        }
    }

    /// Puts the listing in place. One that can't be (the folder went with a Clear, the disk is full) leaves nothing.
    func finish(renamingTo final: URL) -> Bool {
        guard (try? writer.finish(renamingTo: final)) != nil else {
            writer.abandon()
            return false
        }
        return true
    }

    func abandon() {
        writer.abandon()
    }
}
