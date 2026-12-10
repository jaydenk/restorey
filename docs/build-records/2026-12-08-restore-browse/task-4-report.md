# Task 4 report: the agent reads and keeps indexes

Status: DONE_WITH_CONCERNS (green; concerns are minor and listed at the end)
Commit: 7fdfaed8a7a7c4403f331543f1a4c784b944de65 "Browse: the agent reads a backup's listing into an index and keeps it" (no trailers)

## Final test lines (run in two halves, from RestoreyCore/)

- `IndexStoreTests|IndexRunnerTests|StatusPathPurityTests|SnapshotListingTests|SnapshotListRunnerTests`:
  - `Test run with 3 tests in 1 suite passed after 0.075 seconds.`
  - `Test run with 33 tests in 4 suites passed after 92.536 seconds.`
- `CacheClearRunnerTests|CacheSizeMeterTests|ResticInvocationTests|HistoryPresentationTests|RestoreRunnerTests`:
  - `Test run with 90 tests in 2 suites passed after 0.024 seconds.`
  - `Test run with 35 tests in 3 suites passed after 145.479 seconds.`
- After adding one more test: `SnapshotListingTests` gave `Test run with 10 tests in 1 suite passed`, and `IndexStoreTests` gave `Test run with 6 tests in 1 suite passed`.
- App: `** BUILD SUCCEEDED **` (xcodebuild Debug, build/dd-check).

## What caused the hang

The code had a bug. The test's shape was not the cause. I ran the test on its own and it sat at 99.6 % CPU with no restic left. `sample` showed `PlanRunner.indexSnapshot` going round its `while let current = indexRead` loop (PlanRunner+Index.swift lines 52–66). The steps:

1. The window's request displaced the setting's read, then waited on `current.task.value`.
2. Only the request that started a read cleared `indexRead`, after its own `await task.value`.
3. When the read ended, both awaiting requests (the window and the setting loop) could resume. If the window resumed first, it found `indexRead` still pointing at the finished read.
4. `stop()` and `await` on a task that has already finished return without suspending. So the loop never gave up the actor, and the owner could never clear `indexRead`.

The suspicion in the brief (the helper's shell keeps stderr open) was not what caused the hang. On its own it would only make an `eventually` time out after 2 s. Also, in the runner restic ends promptly after a stop, even while the helper is holding it. But that suspicion did point to a real test problem: several tests waited for an effect that can only follow the stop and then released afterwards, so they raced. Those tests are now fixed.

## Changes beyond what was already written

Code:
- **The read's own task clears `indexRead`, then calls `startNextSettingIndex()`.** Whoever sees the read finished now finds the slot free. This fixes the spin.
- **New counter `windowRequestsWaiting`.** While a window request waits for a read to end, the setting's queue does not take the slot. A setting request that finds a window waiting goes back to the front of the queue. This stops the window and the setting stopping and restarting each other's reads.
- **New `IndexRead.wantedBySetting`.**
  - A window that displaces a read the setting wants puts it back in the queue (no duplicate entry).
  - A setting request that joins a window's read for the same backup marks it as wanted.
  - `cancelIndexing(.window)` on a read the setting also wants hands it back to the setting instead of stopping it.
- **New counter `windowCancels`.** If the window is closed while its request is still waiting for another read to end, its own read no longer starts, and the request throws "Restorey stopped reading this backup’s contents." Before, it would have run restic for a window that was already closed.
- **`settingIndexesFinished()`** starts the queue itself if something is queued and nothing is running, instead of only yielding. It cannot spin forever.
- **`IndexStore.prune(..., unfinished: Bool = true)`.** The prune after a list of backups now passes `unfinished: false`, so it never removes a `.partial`, including in the least-recently-used pass. Before, it ran in a detached task beside a read and could delete the file being written, which made that read fail at the rename. The prune at the end of a read (one read at a time) still clears `.partial` files.
- **`IndexSink.finish`** now abandons the writer when finishing fails (rename or disk error). `SnapshotIndexWriter.finish` had left the `.partial` behind.
- **AgentState+Status.swift:** moved the doc comment for `noteResticCacheBytes` back to that method. It had ended up above `setIndexing`.

Tests:
- **New IndexStoreTests:**
  - `pruningWithoutUnfinishedLeavesAFileBeingWritten` (failed to compile first)
  - `aSinkThatCannotFinishRemovesItsUnfinishedFile` (failed first)
- **New IndexRunnerTests:**
  - `aWindowClosedWhileItsRequestWaitsStartsNoRead`
  - `theWindowAskingForTheBackupTheSettingIsReadingJoinsThatRead`
- **New SnapshotListingTests:** `theItemCountIsTheSummarysFilesAndFolders` (17 from the summary; nil without one).
- **Changes to existing IndexRunnerTests:**
  - The window-first, delete and Clear tests now release the helper as soon as `stopAsked(f, id)` is true: the read of `id` has been asked to stop, or it is no longer the read under way. Before, they waited for an effect that only follows the stop.
  - The window-first test also checks the order: the window's listing is no later than the displaced one's, by modification date.
  - `aBackupAlreadyIndexedIsNotReadAgain` now uses a helper that exits 1 instead of one that holds restic. If the code wrongly started restic, the test now fails instead of hanging.
  - `holdRestic` now has a comment explaining when to release.

## Judgement on `itemCount` (item 3)

The equality assertion holds against the vendored restic. The ancestor folders that `ls` lists are also counted in the summary's `dirs_*`. I kept the assertion as it was.

## Review notes (item 4)

- **(a) Reentrancy:** fixed as above. Two requests for the same backup join one read.
- **(b) IndexSink:** it is used only from the stdout drain while restic runs. `finish` and `abandon` run in `offActor` after `runStep` returns, and `runStep` returns only after both drains have reached end of file. So nothing uses it from two threads at once.
- **(c) Leftover files:** none are left after a failed, cancelled or unfinishable read. Covered by the tests and the `finish` fix.
- **(d) Disk work off the actors:** all disk work goes through `RestoreFolder.offActor`, a detached task, or the cache meter. `StatusPathPurityTests` passes.
- **(e) Clear:** `clearResticCache` stops the read, waits for it to end, then clears the listings and restic's cache inside `runExclusively`. Covered by the Clear test.

## Concerns

1. `aWindowClosedWhileItsRequestWaitsStartsNoRead` does not always exercise the "still waiting" path. restic ends a stopped read in milliseconds, so the window's own read has sometimes already started when the test closes the window. Both paths give the same outcome, and the test asserts that outcome.
2. A window request that is waiting when Clear runs can start its read straight after `stopAllIndexing`, before the clear. The clear then reports busy, or that read fails at the rename. Nothing is left half-written. This is rare.
3. A listing finished between a list of backups and that list's detached prune can be pruned if its backup is newer than the list. It is then just read again.
4. The brief named `RunnerDependencies.listingsDirectory` and `Agent/main.swift`. The implementation that was already written instead gets the listings folder from `cacheDirectory`'s parent, which is `<Identity.cachesDirectory()>/listings`, as the Global Constraints require. I left that as it was.
5. The progress line uses the summary count, so it should not show more read than expected. This holds against the vendored restic.
