import Foundation

/// The agent's XPC interface, served on the Mach service `Identity.agentLabel` to the app only (the
/// listener checks the caller's code signature).
///
/// Every reply is `(payload, error)`: exactly one is non-nil. The payload is JSON (`XPCCoding`), the
/// error a sentence in Australian English to show as is. Plan IDs are UUID strings.
///
/// Mutating calls (`savePlan`, `deletePlan`, `pause`, `cancel`, `resume`, `confirmRecoveryKit`, `backUpNow`,
/// `createRepository`, `saveNetworkSettings`, `runUploadSpeedTest`, `dismissOffMacNote`,
/// `removeEarlierSnapshotsAfterNextBackup`, `clearResticCache`) reply with
/// the new `AgentStatus`. While a config error is reported, all of them are refused, and so are `history`, `recoveryKit`,
/// `resticCommand`, `listSnapshots` and the earlier-snapshots calls. While draining, all of them, `adopt`,
/// `probeRepository`, `listSnapshots` and the earlier-snapshots calls are refused, except `pause` and `cancel`: the user can still stop a long first backup,
/// the run then ends paused, the drain completes and the next agent honours `pausedUntil`.
///
/// Only `recoveryKit` replies with secrets, and only to this connection, which the listener accepts from
/// the signed app alone. The agent never logs that reply.
@objc public protocol AgentXPC {
    /// `HelloRequest` → `HelloReply`.
    func hello(_ request: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// → `AgentStatus`.
    func status(withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// `SavePlanRequest` → `AgentStatus`. The agent is the only writer of config and secrets.
    /// `plan.hasCheckInURL == false` deletes any stored check-in URL, so callers carry it over from the
    /// stored plan like any other field and set it false only when the user removes the URL.
    func savePlan(_ request: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// `NetworkSettings` → `AgentStatus`. The Mac-wide network rules, saved with Wi-Fi names trimmed; settings
    /// with a problem (`NetworkSettings.validationErrors`) are refused with every reason.
    func saveNetworkSettings(_ request: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// `NotificationSettings` → `AgentStatus`. Which notifications are posted, saved as sent.
    func saveNotificationSettings(_ request: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// `RestoreSettings` → `AgentStatus`. "Keep new backups ready to browse", saved as sent; it applies from the next
    /// backup's end and reads nothing already backed up.
    func saveRestoreSettings(_ request: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// → `AgentStatus`. Runs an upload speed test on the current network now, or joins one in flight, and replies once it
    /// has ended. A test that fails isn't an error: the status then carries the failure (`uploadSpeed.record`). What
    /// refuses it, with a sentence (`SpeedTestRefusal.message`), is no network, a constrained or expensive network, a
    /// skipped Wi-Fi network, and restic running a command against a networked repository.
    func runUploadSpeedTest(withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// → `AgentStatus`, with the cache's new size (`resticCacheBytes`). Empties restic's cache folder, never the folder
    /// itself or anything outside it. Refused ("A backup is running. Try again when it has finished.") while restic runs
    /// or waits to run for any repository; no backup starts while the folder is being emptied.
    func clearResticCache(withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// Removes the plan, its secrets, credentials file and history. Never touches the repository.
    func deletePlan(_ id: String, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// One plan, or every plan when `planID` is nil.
    func backUpNow(_ planID: String?, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// `PauseRequest` → `AgentStatus`. Pauses for 1 hour, 4 hours or until tomorrow (`PauseLength`), then resumes
    /// on its own. Any other length is refused and pauses nothing.
    func pause(_ request: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// Stops the plan's run in progress and nothing else: the schedule carries on and no pause is set. The run
    /// ends cancelled, which is neither a failure nor a short retry. With no run in progress the status is
    /// returned unchanged.
    func cancel(_ planID: String, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// Clears the pause and, if the plan was paused and isn't stopped, starts a backup at once as Back Up
    /// Now does (Ruling R59); its refusals come back as the error.
    func resume(_ planID: String, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// Runs `restic init`: the only call that ever does.
    func createRepository(_ planID: String, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// → `AdoptReport`.
    func adopt(_ planID: String, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// → `RepositoryProbe`: what is at the plan's repository address (`restic cat config`, then the adopt
    /// listing if a repository is there). Changes nothing. Setup calls it after saving the plan.
    func probeRepository(_ planID: String, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// `CredentialProbeRequest` → `RepositoryProbe`: what `probeRepository` would find with these credentials in place
    /// of the keychain's, which are left as they are. A check, not a run: nothing is saved or recorded.
    func probeRepositoryCredentials(_ request: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// → `EarlierSnapshotsPreview` (Task 14b): what the plan's retention would remove from its earlier snapshots (from
    /// before an adoption, and of previous folder lists). A `forget --dry-run` that takes no lock: nothing is removed
    /// and nothing is recorded.
    func previewEarlierSnapshots(_ planID: String, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// → `SnapshotListReply`: the snapshots under the plan's host label, newest first, for the Restore Files list. Each
    /// ID is restic's full one and nothing else (`SnapshotEntry.isValidID`). `restic snapshots` in the repository's
    /// queue, so it waits behind a backup; nothing is changed or recorded, and no secret is in the reply.
    func listSnapshots(_ planID: String, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// `IndexRequest` → the backup's listing, compressed (design of 8 Dec 2026, browsing): reads the backup's whole
    /// contents into its listing first when there isn't one (about a minute for a home folder; progress is in
    /// `AgentStatus.indexing`), then opens it and replies with its lzfse stream, which the app parses with
    /// `SnapshotIndex.parse(compressed:expecting:)`. The listing is encrypted with a key only the agent holds, so only
    /// the agent opens it (owner, 8 Dec 2026).
    ///
    /// The one reply that isn't JSON: the reply's `Data` is the stream itself, about 21 MB for a home folder, which
    /// JSON would grow by a third as base64. XPC carries data that size out of line (Mach out-of-line memory), not in
    /// the message. Reads only, takes no lock, records nothing.
    func loadIndex(_ request: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// → `AgentStatus`: stops the read the Restore Files window asked for, if one is under way.
    func cancelIndexing(withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// `RestoreRequest` → `AgentStatus` (design of 8 Dec 2026): starts a restore of one snapshot, whole or one folder or
    /// file, into a new folder in Downloads that the agent names and makes; nothing on the Mac is replaced. The reply
    /// comes once the restore is waiting its turn in the repository's queue: its progress (`PlanStatus.restore`) and
    /// its ending (`PlanStatus.lastRestore`) come with later statuses. Recorded in History. No secret is in the reply.
    func restore(_ request: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// → `AgentStatus`: stops the plan's restore, waiting or running. Its backups are left alone, as Cancel Backup
    /// leaves a restore alone.
    func cancelRestore(_ planID: String, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// `EarlierSnapshotsRequest` → `EarlierSnapshotsRemoval` (Task 14b): removes the confirmed snapshots a fresh preview
    /// still puts in the confirmation's action, and nothing else. Recorded in History. Waits its turn in the repository's
    /// queue and for another client's lock (`--retry-lock`), so it can take minutes.
    func removeEarlierSnapshots(_ request: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// `EarlierSnapshotsRequest` → `AgentStatus` (Task 14b): setup's confirmed removal, kept with the plan and run after
    /// its next backup that saves the data.
    func removeEarlierSnapshotsAfterNextBackup(_ request: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// → `[RunRecord]`, newest first: one plan's records, or every plan's when `planID` is nil.
    func history(_ planID: String?, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// → `RecoveryKitSecrets`: the plan and every secret stored for it, for the recovery kit. The only call
    /// that returns secrets.
    func recoveryKit(_ planID: String, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// → `ResticCommandReply`: the plan's backup as shell text for Terminal, built from the invocation a backup starting
    /// now would get, with every secret a placeholder (`ResticCommandText`). Read-only: reads no secret, starts nothing
    /// and records nothing. Answered while draining; refused under a config error.
    func resticCommand(_ planID: String, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// → `AgentStatus`, after running the agent's Full Disk Access probe; the status is also pushed.
    func probeFullDiskAccess(withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// → `AgentStatus`. Hides the plan's "No off-Mac monitoring" note for good (`offMacNoteDismissed`).
    func dismissOffMacNote(_ planID: String, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// The user says the recovery details are saved. A plan never runs on its own before this. `request` is a
    /// `ConfirmRecoveryKitRequest` as JSON, or the bare plan ID an app from before it sends (read as no digest and
    /// nothing started) → `AgentStatus`. A digest that no longer matches the plan refuses it with nothing confirmed;
    /// `startFirstBackup` starts setup's first backup together with the confirmation (Task 9).
    func confirmRecoveryKit(_ request: String, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// → `NotificationPermissionReply`. Asks from the agent, which is what posts the notifications.
    func requestNotificationPermission(withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// → `LocationPermissionReply` once the user has answered. Asks from the agent, which is what reads the
    /// Wi-Fi name: macOS reveals it only to a process with Location Services authorisation.
    func requestLocationPermission(withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// → `LocationPermissionReply` at once, never asking: whether Location Services is on for the Mac (read afresh,
    /// for a few seconds at most, else the last value known) and the agent's authorisation. The Network pane asks
    /// when it appears and whenever Restorey comes to the front (Task 15 fix round 1).
    func locationAccess(withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// → `DrainReply` once no run is in flight. No timeout: a long first backup is waited for, and no
    /// new run starts meanwhile. The agent then exits and launchd starts the new binary.
    func prepareForRestart(withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// → `DrainReply`, like `prepareForRestart`, but the agent does not exit: it stays up, drained and
    /// refusing every mutating call but `pause` and `cancel`, so the app's `unregister()` stops this drained process
    /// rather than a fresh one launchd's `KeepAlive` started. Used before `unregister()` then `register()`.
    func prepareForReregistration(withReply reply: @escaping @Sendable (Data?, String?) -> Void)
}

/// What the app exports on its connection so the agent can push status. Pushed on every phase change,
/// and at most twice a second while a run reports progress.
@objc public protocol AgentClientXPC {
    /// `AgentStatus` JSON.
    func statusChanged(_ status: Data)
}
