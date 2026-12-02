# Task 7 report: Clear restic's cache

## What was implemented

- `CacheClear.clear(_:)` (`RestoreyCore/Sources/RestoreyCore/Restic/CacheClear.swift`): empties the folder, never the
  folder itself. `lstat` on the folder (missing: returns 0, makes nothing; not a real folder, a link included: throws
  `Unreadable`, removes nothing). Each entry is named from its folder's listing, checked to be a direct child of that
  folder (one component, not `.`/`..`, parent path equal to the folder), and `lstat`ed: a real sub-folder is emptied
  the same way and `rmdir`ed; anything else (file, link) is `unlink`ed, so a link goes as a link and its target is never
  reached. Freed bytes are regular files' `st_size`. Entries that can't be removed are collected (a sub-folder whose
  contents couldn't all go isn't named again) and thrown as `Incomplete(paths:freed:)` after the rest are removed.
- `RepositoryQueues.runExclusively(_:)` (see invariant below), `enqueue` unchanged in contract and still synchronous.
- `AgentError.cacheBusy` → "A backup is running. Try again when it has finished." (kept with its closing stop, like the
  other two-sentence messages shown as they are).
- `PlanRunner.clearResticCache()` in `PlanRunner+Listings.swift`: inside `deps.queues.runExclusively`, refuses if
  `deps.supervisor.all()` is non-empty, otherwise runs `CacheClear.clear(deps.cacheDirectory)` on its own thread
  (`OwnThread`, it blocks on the file system). Nil from the queues or a live supervised process → `.cacheBusy`. Then a
  forced measurement (`measureCacheSize(force: true)`, awaited through `cacheSizeMeasured()`), so the state's
  `resticCacheBytes` is the new size, and `agent.log` gets "Cleared restic’s cache: freed <size>" (en_AU). A partial
  failure re-measures too, then throws `.operationFailed(<Incomplete sentence>)`, which the XPC service logs as the
  refusal. `measureCacheSize(afterPrune:)` was renamed `measureCacheSize(force:)` (two reasons to force now; one caller
  in `PlanRunner+Backup.swift`).
- `AgentState.clearResticCache()` (`AgentState+Runs.swift`): `requireMutable()` (config error, draining), then the
  runner, then the status.
- XPC: `AgentXPC.clearResticCache(withReply:)` → `AgentStatus`, listed among the mutating calls in the header comment;
  `AgentService` uses `respond(reply, "clearResticCache")`, which logs refusals; the success line is the runner's (one
  line per clear, as `runUploadSpeedTest` does); `AgentConnection.clearResticCache()` is a `statusCall` (300 s timeout,
  since a large cache is many small files).
- Words: `SettingsGeneral.cacheRowLabel` ("restic’s cache"), `cache(bytes:locale:)` ("1.2 GB" / "Not measured yet",
  `DisplayFormat.size`), `clearCacheButtonTitle` ("Clear…"), `clearCacheConfirmTitle` ("Clear"), `clearCacheQuestion`
  (title and body verbatim from the brief).
- Row: `GeneralPane` gets `LabeledContent("restic’s cache")` after Logs (the Logs row and its Create Diagnostic
  Report… button untouched): the size from `(supervisor.status ?? supervisor.lastKnownStatus)?.resticCacheBytes`, a
  spinner and the button disabled while a clear is in flight, and the refusal's sentence under the row
  (`SeverityText`). The question is an `NSAlert` with `.informational` style, Clear then Cancel, run through
  `WindowActivation.runModal`: the same standard pattern `DiagnosticReportFlow` uses. There is no shared standard-alert
  builder in `App/Controls/` (only `DestructiveAlert`, which is the destructive one), so I followed that pattern inline
  rather than extracting one.
- Documents: README "Using Restorey" (the General bullet, and a **Clear…** paragraph with the question's words, what is
  removed, the refusal, and that the next backup raises no folder-listings alert); UI design §6.1 (a dated v0.1 release
  addition, in the section's style).

## How `runExclusively` guarantees exclusion

`tails` is non-empty whenever any job is queued or running: a job's entry is removed only in `finished(key:id:)`, which
`Job.value()` calls after the job's task has completed (and only for the newest job of the key, which completes after
all earlier ones). So an entry may outlast its work (a refusal a moment longer than needed) but never the reverse.
`runExclusively` checks `tails.isEmpty && exclusive == nil` and sets `exclusive` (a task awaiting the work) in one
synchronous stretch on the actor, before its first suspension, so nothing can be enqueued between the check and the
hold. From then on `enqueue` (still synchronous) sets a key's first job's predecessor to `tails[key]?.task ?? exclusive`:
a key with no tail waits for the exclusive work directly; a key with a tail got that tail after the exclusive work
began (it began with no tails), so it waits through it. No job is refused, lost or reordered within its key. A second
`runExclusively` while one runs is refused. The clear's supervisor check runs inside the hold, so with respect to
queue-launched restic it is atomic too. Mutation check: dropping `?? exclusive` makes
`workEnqueuedDuringExclusiveWorkWaitsForIt` fail (2 issues).

## Restic outside the queues (Review Focus 2)

- Every `ResticProcess` the agent starts is built in one place, `PlanRunner.runStep` (`PlanRunner+Steps.swift`), and
  every `runStep` call site is inside a `deps.queues.run`/`enqueue` turn: backups and maintenance (`backupSlot`),
  recovery's unlocks, create/adopt/probe, the measurement after an adopt, the earlier-snapshots previews and removals,
  the listings `cat config` (inside the backup's turn), and the credentials probe (`checkCredentials` → `check` →
  `deps.queues.run`). So a credentials probe is not outside the queues; held mid-run it refuses the clear through the
  queue (test `aCredentialsCheckInFlightRefusesIt`).
- The upload speed test (`SpeedTester`, `PlanRunner+SpeedTests.swift`) runs `/usr/bin/networkQuality`
  (`NetworkQuality.executable`), never restic, so it never touches restic's cache folder and isn't in
  `SupervisedProcesses`. A speed test in flight therefore doesn't refuse the clear (pinned by
  `aSpeedTestInFlightDoesNotRefuseIt`). This departs from the brief's wording ("with a … speed test in flight,
  .cacheBusy") on purpose, per the controller's instruction for out-of-queue work that provably never touches the cache.
- `SupervisedProcesses` already had a read-only accessor, `all() -> [pid_t]`; no new one was added. The clear refuses
  when it is non-empty, inside the exclusive hold (test `resticOutsideTheQueuesRefusesIt` inserts a live entry with
  nothing queued; mutating the check away makes it fail).

## Tests and TDD evidence

New: `CacheClearTests` (4), `RepositoryQueuesTests` +4 (`exclusiveWorkRunsWhenNothingIsQueued`,
`exclusiveWorkIsRefusedWhileAnythingIsQueuedOrRunning`, `aSecondExclusiveCallIsRefusedWhileTheFirstRuns`,
`workEnqueuedDuringExclusiveWorkWaitsForIt`), `CacheClearRunnerTests` (7, `.runsRestic`: `itClearsAndReportsTheNewSize`,
`aRunningBackupRefusesIt`, `resticOutsideTheQueuesRefusesIt`, `aCredentialsCheckInFlightRefusesIt`,
`aSpeedTestInFlightDoesNotRefuseIt`, `aBackupStartedDuringAClearWaits`, `aConfigErrorOrADrainRefusesIt`),
`ListingsRunnerTests.aBackupAfterAClearRaisesNoListingsAlert`, `SettingsGeneralTests` +2.

RED/GREEN:

1. `swift test --package-path RestoreyCore --filter CacheClearTests` → RED: `error: cannot find 'CacheClear' in scope`
   (expected: the type didn't exist). GREEN: `Test run with 4 tests in 1 suite passed`.
2. `--filter RepositoryQueuesTests` → RED: `error: value of type 'RepositoryQueues' has no member 'runExclusively'`.
   GREEN: `Test run with 19 tests in 1 suite passed`. Mutation (barrier removed): `failed … with 2 issues`, restored.
3. `swift build --build-tests` for the runner tests → RED: `value of type 'AgentState' has no member
   'clearResticCache'`, `type 'AgentError' has no member 'cacheBusy'`. GREEN: `--filter
   "CacheClearRunnerTests|aBackupAfterAClearRaisesNoListingsAlert"`: the 7 runner tests passed;
   `aBackupAfterAClearRaisesNoListingsAlert` first failed at `activeAlerts.isEmpty`: my test was wrong (its second,
   pre-clear backup was itself flagged with thresholds at 1, and a backup with no figure neither raises nor clears that
   alert, `AlertPolicy`). Rewritten to clear after the first backup (whose successor would be flagged without the clear,
   as `aFlaggedBackupIsStillASuccess` shows): passed alongside `aFlaggedBackupIsStillASuccess`. Supervisor mutation:
   `resticOutsideTheQueuesRefusesIt` failed with 2 issues, restored.
4. `--filter SettingsGeneralTests` → RED: `type 'SettingsGeneral' has no member 'cacheRowLabel'` / `'cache'`. GREEN: 8
   tests passed.

Note: `aBackupAfterAClearRaisesNoListingsAlert` needed no change in the listings code: 75c7709's empty-before rule
already gives no figure, as the design says; the test pins it for a clear made through the new call.

`aBackupStartedDuringAClearWaits` holds the exclusive turn through the runner's own `deps.queues` with work that waits,
standing in for the clear (which is too quick to catch mid-way and has no seam); it proves a backup through the runner
waits for that hold and then runs.

## Final `scripts/ci.sh`

First full run failed one test: `StatusPathPurityTests.readsNothingFromTheDisk` flagged
`RestoreyCore/Restic/CacheClear.swift` for `standardizedFileURL` (the scan forbids calls that may follow links in
`RestoreyCore/Restic`). Fixed at the root by using `directory.path` (no stat, no link followed), not by allowlisting.
Re-run, last lines:

```
􀢂  Test run with 1475 tests in 107 suites passed after 27.539 seconds with 1 known issue.
􁁛  Test run with 506 tests in 34 suites passed after 475.407 seconds.
** TEST SUCCEEDED **
==> All CI checks passed
```

(The known issue is the pre-existing `ResticSlots` self-test, `aTestPastItsLimitIsAnIssueAndIsCancelled`.)

## Commits

- `c2aadf1` Repository queues: exclusive work, taken only when nothing is queued or running, which every later job waits for
- `0f36c86` Clear restic’s cache from Settings, refused while restic is running

## Files changed

- New: `RestoreyCore/Sources/RestoreyCore/Restic/CacheClear.swift`,
  `RestoreyCore/Tests/RestoreyCoreTests/Restic/CacheClearTests.swift`,
  `RestoreyCore/Tests/AgentCoreTests/CacheClearRunnerTests.swift`
- Modified: `RestoreyCore/Sources/RestoreyCore/Runs/RepositoryQueues.swift`,
  `RestoreyCore/Tests/RestoreyCoreTests/Runs/RepositoryQueuesTests.swift`,
  `RestoreyCore/Sources/AgentCore/PlanRunner+Listings.swift`, `RestoreyCore/Sources/AgentCore/PlanRunner+Backup.swift`
  (rename only), `RestoreyCore/Sources/AgentCore/AgentError.swift`, `RestoreyCore/Sources/AgentCore/AgentState+Runs.swift`,
  `RestoreyCore/Sources/RestoreyCore/XPC/AgentProtocol.swift`, `Agent/AgentService.swift`, `App/AgentConnection.swift`,
  `RestoreyCore/Sources/RestoreyCore/App/SettingsGeneral.swift`, `RestoreyCore/Tests/RestoreyCoreTests/App/SettingsGeneralTests.swift`,
  `App/Settings/GeneralPane.swift`, `RestoreyCore/Tests/AgentCoreTests/ListingsRunnerTests.swift`, `README.md`,
  `docs/superpowers/specs/2026-11-12-restorey-v0.1-ui-design.md`

## Self-review

- Removed a duplicate log line on a partial failure (runner `agentLog` plus the service's refusal line); the service's
  line stays.
- Rewrapped doc comments I had pushed past 120 columns.
- `CacheClear` no longer calls `standardizedFileURL` (purity scan, above).
- Checked the brief's interfaces: `CacheClear.clear(_:) throws -> Int64`, `runExclusively<T: Sendable>(_:) async -> T?`,
  `PlanRunner.clearResticCache() async throws`, `AgentError.cacheBusy`, the XPC call, the app call, `cache(bytes:)`
  (with a defaulted `locale:`, as the other formatters take one) and `clearCacheQuestion: (title:, body:)`. Added
  `cacheRowLabel`, `clearCacheButtonTitle`, `clearCacheConfirmTitle` so the words are tested in one place.
- The row and the alert have not been exercised live (the app was not installed or launched); `ci.sh` builds them.

## Concerns

- The brief's `resticOutsideTheQueuesRefusesIt` wording expected a speed test to refuse; it doesn't, because it runs no
  restic and never reads the cache (see above). Say if you want it refused anyway.
- The design says "entries are removed one by one after checking each resolves inside the folder". The check here is
  structural (each name is a direct child from the folder's own listing, never following a link) rather than resolving
  paths, which would follow links; this is the stronger guarantee, and `aLinkIsRemovedAndItsTargetIsNot` pins it.
- A folder that is itself a link is refused (`Unreadable`), so a cache folder someone replaced with a link is never
  cleared through it.

## Fix round 1 (hardening, commit a3fa8f8)

What changed:

1. `CacheClear` walks by file descriptor (signatures checked in `man 2 open` (openat), `man 2 unlink` (unlinkat),
   `man 3 opendir` (fdopendir), `man 2 stat` (fstatat)). The folder is opened with
   `O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC` (ENOENT → 0; ELOOP/ENOTDIR, a link or not a folder → `Unreadable`,
   nothing removed). Names are read in full through `fdopendir` on a `dup` of the descriptor (closed by `closedir`;
   closed by hand if `fdopendir` fails, since it takes the descriptor only on success), before anything is removed, so
   removing doesn't disturb `readdir`. Each entry: `fstatat(fd, name, AT_SYMLINK_NOFOLLOW)`; a real folder is entered
   with `openat(fd, name, O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC)`, emptied, its descriptor closed, then
   `unlinkat(fd, name, AT_REMOVEDIR)`; anything else `unlinkat(fd, name, 0)`. Freed bytes are `st_size` of regular files
   actually unlinked. No path is resolved; `StatusPathPurityTests` passes with its allowlist untouched. The
   `isDirectChild` helper is gone (a one-component check on the listed name remains, described as what it is).
2. `errno` is captured into a local immediately after each failing POSIX call and passed to `noteFailure`; a sub-folder
   that can't be opened or listed is recorded as not removed and never counted. New `aSubfolderThatCannotBeListedIsReported`
   (mode 0o000, restored in `defer`). Also added `aFolderThatIsALinkIsRefused`.
3. A partial clear logs to `agent.log` (ERROR) "Cleared part of restic’s cache: freed <size>; <n> items couldn’t be
   removed" ("1 item" when one: the requested text with the singular agreeing), still forces the measurement and still
   throws `.operationFailed(<Incomplete sentence>)`. Tested at runner level: `aPartialClearLogsWhatWasFreed` (a 0o000
   sub-folder in the fixture's cache).
4. `aBackupStartedDuringAClearWaits` now records the wrapper's calls when the hold begins and asserts none at all were
   added while it lasts, polling `queues.pendingKeyCount == 1` (`eventually`) instead of sleeping 300 ms; afterwards the
   first new call is the backup. New `aQueuedTurnWithNoProcessRefusesIt` (a gated turn on the runner's queues, no restic,
   supervisor empty → `.cacheBusy`, marker kept; allowed once the turn ends). The runner test file now uses
   `@testable import RestoreyCore` for `pendingKeyCount`.

RED / GREEN:

- RED, `swift test --package-path RestoreyCore --filter "CacheClearTests|CacheClearRunnerTests"` before the code change:
  `aPartialClearLogsWhatWasFreed() recorded an issue … Expectation failed: f.agentLog.value.contains("Cleared part of
  restic’s cache: freed \(freed); 1 item couldn’t be removed")` (expected: no such line yet).
- Not RED: `aSubfolderThatCannotBeListedIsReported` and `aFolderThatIsALinkIsRefused` passed against the old
  Foundation-based walk too (it already reported an unlistable folder and refused a link). They are characterisation
  tests guarding the rewrite. `aQueuedTurnWithNoProcessRefusesIt` and the reworked `aBackupStartedDuringAClearWaits`
  also passed at once: they pin existing behaviour more tightly, no code was missing.
- GREEN after the change:
  - `--filter "CacheClearTests|StatusPathPurityTests|RepositoryQueuesTests"`: `Test run with 28 tests in 3 suites passed`
  - `--filter CacheClearRunnerTests`: `Test run with 9 tests in 1 suite passed after 7.664 seconds`
  - `swift build --package-path RestoreyCore`: `Build complete!`
- Full `ci.sh` not run this round, as agreed.
