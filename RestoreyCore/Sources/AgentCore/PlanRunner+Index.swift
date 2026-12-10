import CryptoKit
import Foundation
import RestoreyCore
import Synchronization

/// Reading a backup's contents into its index (design of 8 Dec 2026, browsing): `restic ls --no-lock <id>`, streamed
/// straight into a compact compressed, encrypted file (`SnapshotIndex`) whose contents the Restore Files window asks
/// for (`loadIndex`).
///
/// - Outside the repository's queue, like the list of backups: it reads only and takes no lock, so it runs beside a
///   backup or a restore. About fifty seconds for a home folder on B2, once per backup; the file is kept.
/// - One read at a time across the agent. The window's request comes first: it stops a read the "keep new backups
///   ready" setting started for another backup, and that one is read afterwards. Closing the window stops only the
///   window's read.
/// - Not a run of the plan and never recorded. Its handle is its own (`indexRead`), not among the plan's runs or
///   measurements, so Pause Backups and Cancel Backup leave it alone; the system stop (`interruptAll`) and a delete of
///   the plan (`stopIndexing`) stop it. Registered with the state while restic runs, so a drain and a delete wait for
///   it; the plan's listings go with the plan.
/// - The file is whole or absent: written under a temporary name and renamed only when restic exited 0.
/// - Encrypted (owner, 8 Dec 2026) with the plan's listing key, which the agent makes, keeps in the Keychain and
///   alone uses: only the agent opens a listing, and the window gets its compressed contents (`loadIndex`).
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
        /// The read's only registration: reached by the window's Cancel and close, the system stop and a delete.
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
        // A listing already here is used as it is, once it has opened with the plan's key: one that doesn't (damaged,
        // or under a key since replaced) is removed and read again. With no key yet, any file there is removed.
        let key = try listingKey(planID: planID, creating: false)
        let ready = await RestoreFolder.offActor {
            IndexStore.open(caches: caches, planID: planID, snapshotID: snapshotID, key: key) != nil
        }
        if ready { return }

        // A window closed while its request waited for another read to end: its own read then doesn't start.
        let windowCancelsBefore = windowCancels
        if requester == .window { windowRequestsWaiting += 1 }
        while true {
            // A Clear going ahead: this read starts after it (it would remove what the read writes).
            if cacheClearing {
                await waitForCacheClear()
                continue
            }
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

    /// The backup's listing for the Restore Files window: its compressed contents, decrypted here so the key and the
    /// file stay with the agent, and the app parses them. Reads the backup first when there is no listing to open
    /// (`indexSnapshot`, as the window), so the window's Cancel and close stop it as before. Holds the compressed
    /// stream only, about 21 MB for a home folder, never the listing decompressed.
    public func loadIndex(_ request: IndexRequest) async throws -> Data {
        let caches = cachesRoot
        let (planID, snapshotID) = (request.planID, request.snapshotID)
        // Twice at most: a listing removed between the read and this (a Clear, a prune, a key replaced) is read once
        // more.
        for _ in 0..<2 {
            try await indexSnapshot(request, for: .window)
            let key = try listingKey(planID: planID, creating: false)
            let opened = await RestoreFolder.offActor {
                IndexStore.open(caches: caches, planID: planID, snapshotID: snapshotID, key: key)
            }
            if let opened { return opened }
        }
        throw AgentError.operationFailed("Restorey couldn’t open what it read of this backup’s contents.")
    }

    /// The plan's listing key, from the Keychain: made and kept there first when `creating` and there is none (or what
    /// is there isn't a key), otherwise nil without one. On the runner's actor with no suspension between the read and
    /// the write, so two reads can never make two keys. A Keychain that can't be read or written throws the sentence,
    /// which names neither the key nor the plan's account.
    func listingKey(planID: UUID, creating: Bool) throws(AgentError) -> SymmetricKey? {
        let account = SecretKey.listingKey(planID)
        do {
            if let text = try deps.secrets.read(account), let key = SnapshotIndex.key(fromText: text) { return key }
            guard creating else { return nil }
            // A value that isn't a key opens nothing: replaced, and the plan's listings are read again under the new one.
            let key = SnapshotIndex.makeKey()
            try deps.secrets.write(SnapshotIndex.text(of: key), for: account)
            return key
        } catch {
            let detail = if case .keychain(let status, let message)? = error as? SecretStoreError {
                " (Keychain error \(status): \(message))"
            } else { "" }
            throw .operationFailed(
                "Restorey couldn’t get the key it keeps this plan’s backup listings safe with from the Keychain\(detail).")
        }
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

    /// Stops the plan's read, if one is under way; the caller waits for it through the state's registration.
    /// `AgentState.deletePlan` is the way in.
    func stopIndexing(planID: UUID) async {
        guard let current = indexRead, current.request.planID == planID else { return }
        await stop(current)
    }

    /// Stops any read and forgets the ones waiting, then waits for the read to end. For Clear, inside its hold, with
    /// new reads held back (`cacheClearing`).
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
        // Made the first time one of the plan's listings is written. Without it nothing is written.
        let key: SymmetricKey
        do {
            guard let made = try listingKey(planID: planID, creating: true) else { throw AgentError.unknownPlan }
            key = made
        } catch {
            return .failure((error as? AgentError) ?? .unknownPlan)
        }
        let opened = await RestoreFolder.offActor { () -> IndexSink? in
            guard let writer = try? SnapshotIndexWriter(
                snapshotID: snapshotID, planID: planID, key: key, partial: final.appendingPathExtension("partial"))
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
    /// A line other than a blank one has come: only the first may be restic's snapshot line.
    private var pastFirstLine = false
    private(set) var failed = false

    /// How often progress is reported, in entries.
    static let reportEvery = 20_000

    init(writer: SnapshotIndexWriter, progress: @escaping @Sendable (Int) -> Void) {
        self.writer = writer
        self.progress = progress
    }

    /// Writes a node's entry. restic 0.20.0 prints the snapshot line first, then only node lines (its own `ls --json`
    /// fixture, `ls.ndjson`); the drain hands on an empty last line when the output ends with a newline. Those are
    /// skipped. Any other line fails the read rather than being dropped: the tree is built from each entry's depth, so a
    /// node missing would file everything after it at that depth under the wrong folder, in a listing that still opened
    /// as whole.
    func consume(_ line: ArraySlice<UInt8>) {
        guard !failed else { return }
        let entry: IndexEntry
        switch LsNode.read(line) {
        case .blank:
            return
        case .snapshot where !pastFirstLine:
            pastFirstLine = true
            return
        case .snapshot, .unreadable:
            failed = true
            return
        case .entry(let node):
            pastFirstLine = true
            entry = node
        }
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
