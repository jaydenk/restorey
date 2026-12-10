# Task 5 report: "Keep new backups ready to browse"

Status: DONE. Commit: 31891b1 `Browse: the setting that keeps new backups ready to browse`

## What changed

- `RestoreyCore/Sources/RestoreyCore/Config/RestoreSettings.swift` (new): `RestoreSettings { keepNewBackupsReady: Bool = false }`, `.defaults` (off). `init(from:)` is written by hand so a missing key decodes as off.
- `AgentCore/PayloadStore.swift`: `ConfigFile.restore: RestoreSettings`, read with `decodeIfPresent ?? .defaults`. This is the same approach `notifications` uses: no schema bump and no migration.
- `XPC/Messages.swift`: `AgentStatus.restore: RestoreSettings?`. It is nil when config.json can't be read, and in a status from an older agent.
- `AgentState+Status.swift`: the status carries `config.restore`. Adds the `restoreSettings` accessor, which the runner reads.
- `AgentState+Plans.swift`: `saveRestoreSettings(_:)`, with `requireMutable` → `serialisedWrite` → `saveConfig` → `pushStatus`.
- XPC: `AgentXPC.saveRestoreSettings` (AgentProtocol.swift), plus a handler in `Agent/AgentService.swift` that logs only on/off, and `AgentConnection.saveRestoreSettings` in `App/AgentConnection.swift`.
- `PlanRunner+Interrupts.swift`: `end(_:_:after:)` takes the backup's record (default nil). The three backup callers pass it: `runBackup`, `startInBackground` and `startFirstBackup`. It runs after `endRun`. The record comes from `backup(…)`, which already covers the maintenance, so restic's lock has been released by then. When `madeSnapshot(outcome)` is true and the setting is on, it calls `queueIndex(IndexRequest(planID:snapshotID:itemCount: nil))`, which returns at once. The snapshot ID is the one in `.success(id)`, or `summary?.snapshotID` for a warning. Only the backup that just ended is queued, so turning the setting on reads nothing older.
- `SettingsGeneral.swift`: `keepNewBackupsReadyTitle` and `keepNewBackupsReadyNote`.
- `App/Settings/GeneralPane.swift`: a toggle and its note straight after the cache row. It reads `(supervisor.status ?? supervisor.lastKnownStatus)?.restore` and is disabled until that is there and the agent is healthy. Saves follow `NotificationsEditModel`'s pattern: a change made during a save is sent once that save returns, and a failure resets the switch and shows `SeverityText`.

## Tests

- AgentStateTests:
  - a config with no `restore` key decodes with the setting off
  - `RestoreSettings` `{}` decodes to the default and round-trips
  - a save is pushed, survives a reload, and leaves the notifications untouched
- SettingsGeneralTests: the toggle's title and note.
- IndexRunnerTests (real restic):
  - with the setting on, a backup is followed by its index, which matches what restic lists, and History gains no listContents record
  - nothing is read when the setting is off, after a failed backup with it on, or after it is turned off again
  - turning it on reads nothing older
  - the next backup completes while the first backup's read is still held: a helper blocks only `restic ls`, picked out by its parent's arguments (`ps -o args= -p $PPID`), and both listings appear afterwards
- Mutation check: with the hook disabled, the 3 positive tests fail (6 issues).

Final summary lines:
- `swift test --filter "AgentStateTests|IndexRunnerTests|SettingsGeneralTests|StatusPathPurityTests|ConfigMigrationTests|MigrationsTests"`:
  - `Test run with 30 tests in 4 suites passed`
  - `Test run with 105 tests in 3 suites passed after 125.038 seconds.`
- `swift test --filter "PlanRunnerTests"`: `Test run with 120 tests in 2 suites passed after 76.557 seconds.`
- xcodebuild: `** BUILD SUCCEEDED **`

## Decisions the brief didn't settle

- `itemCount` is nil. `BackupSummary` has no folder counts (only `treeBlobs`, which counts new tree blobs), so the file count alone would undercount and push progress past the total.
- `ConfigFile.restore` is not optional; it decodes with `?? .defaults`. This matches `notifications` and still needs no migration.
- The note's apostrophes are typographic (’), as in every other string in SettingsGeneral, not the brief's straight ones.
- The no-snapshot case is tested with a failed backup (wrong password), not an unchanged one. The shared fixture lacks `stableAncestors`, so its second backup still made a snapshot.

## Concerns

- No README or CHANGELOG change: the plan gives those to Task 7.
- If the read-ahead ever awaited the read instead of queueing it, `theNextBackupStartsWithoutWaitingForTheRead` would hang rather than fail cleanly. The current code only queues.
