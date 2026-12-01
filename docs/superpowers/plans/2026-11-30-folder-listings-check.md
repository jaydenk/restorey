# Folder-listings check — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Each backup records how many bytes of folder listings it stored (measured from the new pack files restic
writes into its cache), is flagged when that is unusually large for the plan, and the person is told in History, by a
notification and in Diagnostics.

**Architecture:**
- RestoreyCore: a cache-folder listing and the "new bytes" sum (`CachePacks`), the repository ID read from
  `cat config` (`RepositoryConfig`), the rule (`ListingsGrowth`), new fields on `RunRecord`, `PlanRunHistory`,
  `BackupSummary` and `AgentStatus`, the alert condition, History and Diagnostics wording.
- AgentCore: `PlanRunner` learns the ID, lists the cache before and after the backup, fills the record; the agent
  measures the whole cache folder for the status.

**Tech Stack:** Swift 6.4, Swift Testing, SPM (RestoreyCore, AgentCore), the vendored restic `0.20.0-restorey.2`
(unchanged).

**Spec:** `docs/superpowers/specs/2026-11-30-folder-listings-check-design.md`

## Global Constraints

- No restic change: the vendored restic stays `0.20.0-restorey.2`; no new patch.
- The cache folder of a repository is `<deps.cacheDirectory>/<repository id>/data`; only regular files under it count.
- Flag: listings **over 100 MB** and either (baseline ≥ 3 and listings ≥ **5×** the baseline median) or
  (baseline < 3 and listings **over 500 MB**). Bytes are decimal: 100 MB = 100_000_000, 500 MB = 500_000_000.
- Baseline: up to the last **10** earlier backups with `listingsStored`, excluding the plan's first backup and any
  flagged backup.
- A figure that can't be trusted is nil, never 0.
- A flagged backup is never a failure: no `/fail` ping, `lastSuccessAt` moves, retention runs as usual.
- Alert repeat timing is the existing `shouldNotify` (now, 1 h, 6 h, then every 24 h).
- Exact copy:
  - run log: `Folder listings stored: 18.4 MB` (size via `DisplayFormat.size`);
  - History note with a median: `Folder listings 1.1 GB, about 60 times the usual 18 MB`; without one:
    `Folder listings 1.1 GB, unusually large for this plan`;
  - notification title `Unusually large backups — <plan name>`; body
    `This backup stored 1.1 GB of folder listings, about 60 times the usual 18 MB. History shows the backup.`
    (without a median: `This backup stored 1.1 GB of folder listings, unusually large for this plan. History shows
    the backup.`);
  - Diagnostics line `restic cache: 38 GB`, or `restic cache: not measured yet` while nil.
  - "about N times": N = listings ÷ median, rounded to the nearest whole number.
- Never run restic against the owner's B2 repository. Tests use local repositories and temp `--cache-dir`s only.
- No CPU-load or stress tests on the owner's Mac.
- Australian English in every log line, UI string and doc.
- Docs updated in the commit that changes the behaviour (README; the spec if a ruling changes it).
- Commits carry no Co-Authored-By or Claude-Session lines. `TODO.md` is never added.

## Review Focus

1. A backup interrupted, cancelled or failed: no figure, nothing flagged, the "after" listing still never throws out
   of the step (Task 3 test `noFigureForABackupThatMadeNoSnapshot`).
2. `--skip-if-unchanged` (`.unchanged`, no snapshot): no figure, not in the baseline (Task 2 baseline test, Task 3).
3. An unreadable or vanishing cache folder mid-run (restic deletes stale packs): sizes of files gone by the "after"
   listing are not counted and no error escapes (Task 1 `filesRemovedDuringTheRunDontCount`).
4. Old `state.json` / run records without the new keys load, and new keys are omitted when nil (Task 2).
5. A raw (non-S3) repository and a local-folder repository both have cache folders named by ID: the acceptance test
   uses a local repository; nothing in the code may assume S3 (Task 1, Task 3).

---

### Task 1: Measure new pack files in a repository's cache folder

**Files:**
- Create: `RestoreyCore/Sources/RestoreyCore/Restic/CachePacks.swift`
- Create: `RestoreyCore/Sources/RestoreyCore/Restic/RepositoryConfig.swift`
- Modify: `RestoreyCore/Sources/RestoreyCore/Restic/ResticMessage.swift` (`BackupSummary` gains `treeBlobs`)
- Test: `RestoreyCore/Tests/RestoreyCoreTests/Restic/CachePacksTests.swift`,
  `RestoreyCore/Tests/RestoreyCoreTests/Restic/ResticInvocationAcceptanceTests.swift`

**Interfaces:**
- Produces:
  - `public struct CachePacks: Sendable, Equatable { public var sizes: [String: Int64] }` — relative path → size of
    every regular file under the folder.
  - `public static func list(_ dataFolder: URL) -> CachePacks?` — a missing folder gives an empty `CachePacks`; any
    other read error gives nil.
  - `public static func storedBytes(before: CachePacks, after: CachePacks) -> Int64` — sum of `after` sizes whose path
    is not in `before`.
  - `public static func dataFolder(cacheDirectory: URL, repositoryID: String) -> URL` — `<cache>/<id>/data`.
  - `public enum RepositoryConfig { public static func id(fromCatConfig output: String) -> String? }` — the JSON `id`
    if it is 64 lower-case hex characters, else nil.
  - `BackupSummary.treeBlobs: Int` (`tree_blobs`, decodes as 0 when absent, like the other counts).

- [ ] **Step 1: Write the failing tests** in `CachePacksTests`:
  - `newFilesAreCounted`: temp folder with `ab/1` (10 bytes); list; add `cd/2` (25 bytes); list; `storedBytes == 25`.
  - `filesRemovedDuringTheRunDontCount`: before has `ab/1` and `ab/2`; remove `ab/2`, add `ef/3` (7 bytes);
    `storedBytes == 7`.
  - `aMissingFolderIsEmpty`: `list` of a path that doesn't exist is `CachePacks(sizes: [:])`, not nil.
  - `anUnreadableFolderIsNil`: folder with mode 000 gives nil (restore the mode in a `defer`).
  - `repositoryIDFromCatConfig`: `{"version":2,"id":"<64 hex>","chunker_polynomial":"3dea92648f6e83"}` gives the
    ID; `{"id":"latest"}`, `not json` and `{"version":2}` give nil.
  - `treeBlobsDecodes`: a summary line with `"tree_blobs":12` gives 12; one without the key gives 0.
- [ ] **Step 2: Run** `cd RestoreyCore && swift test --filter CachePacksTests`. Expected: build failure (types missing).
- [ ] **Step 3: Implement** the interfaces above. `list` uses `FileManager.enumerator(at:includingPropertiesForKeys:
  [.isRegularFileKey, .fileSizeKey])`; an enumerator error other than "no such file" makes the result nil.
- [ ] **Step 4: Run** the same filter. Expected: PASS.
- [ ] **Step 5: Acceptance test** `cacheGainsTheBackupsFolderListings` in `ResticInvocationAcceptanceTests`, in the
  file's existing style (vendored restic, local repository, temp `--cache-dir`): init; `cat config` and parse the ID;
  back up a temp tree of 200 folders with a few files each, with `--verbose=2 --json`; list the cache's data folder
  before and after the backup. Assert: `storedBytes > 0`; `storedBytes >= sum of every per-folder
  metadata_size_in_repo` in the verbose lines; `storedBytes <= that sum + 65_536`; a second backup of the unchanged
  tree stores `< 4_096` bytes. (This is the test that catches restic changing how it caches.) If the upper bound
  fails, measure the real overhead, set the bound to twice it, and record a ruling in the ledger.
- [ ] **Step 6: Run** `cd RestoreyCore && swift test --filter "CachePacksTests|cacheGainsTheBackupsFolderListings"`.
  Expected: PASS.
- [ ] **Step 7: Commit** `Measure the pack files a backup adds to restic's cache, and read the repository ID`.

### Task 2: The rule, and where it is kept

**Files:**
- Create: `RestoreyCore/Sources/RestoreyCore/Restic/ListingsGrowth.swift`
- Modify: `RestoreyCore/Sources/RestoreyCore/Restic/RunOutcome.swift` (`RunRecord`),
  `RestoreyCore/Sources/RestoreyCore/Config/RunState.swift` (`PlanRunHistory`)
- Test: `RestoreyCore/Tests/RestoreyCoreTests/Restic/ListingsGrowthTests.swift`,
  `RestoreyCore/Tests/RestoreyCoreTests/Runs/` (the existing run-state decoding tests' file)

**Interfaces:**
- Consumes: nothing from Task 1.
- Produces:
  - `public struct ListingsGrowth: Codable, Sendable, Equatable { public var bytes: Int64; public var usual: Int64? }`
    (`usual` = baseline median, nil when the baseline had fewer than 3).
  - `public static let minimumBytes: Int64 = 100_000_000`, `earlyBytes: Int64 = 500_000_000`, `ratio = 5`,
    `baselineCount = 10`, `minimumBaseline = 3`.
  - `public struct Thresholds: Sendable, Equatable { minimumBytes, earlyBytes: Int64; ratio: Int64 }` with
    `public static let standard` holding the values below.
  - `public static func of(bytes: Int64, isFirstBackup: Bool, baseline: [Int64], thresholds: Thresholds = .standard)
    -> ListingsGrowth?`
  - `public static func baseline(_ recent: [RunRecord]) -> [Int64]` — `recent` newest first; takes backups with
    `listingsStored != nil`, `listingsGrowth == nil`, `isFirstBackup == false`, up to 10.
  - `RunRecord.listingsStored: Int64?`, `RunRecord.listingsGrowth: ListingsGrowth?`,
    `RunRecord.isFirstBackup: Bool` (JSON omitted when false), all omitted from JSON when nil/false.
  - `PlanRunHistory.repositoryID: String?` (omitted when nil).
  - Median of an even count: the lower of the two middle values (so a figure is flagged only against a real backup's
    size).

- [ ] **Step 1: Write the failing tests** in `ListingsGrowthTests` (MB = 1_000_000):
  - `theFirstBackupIsNeverFlagged`: 2_000 MB, first, empty baseline → nil.
  - `earlyPlansUseTheFiveHundredLine`: baseline `[10 MB, 12 MB]`: 400 MB → nil; 600 MB → `ListingsGrowth(bytes:, usual: nil)`.
  - `smallListingsAreNeverFlagged`: baseline five × 1 MB: 99 MB → nil.
  - `fiveTimesTheUsual`: baseline `[20, 22, 24] MB` (median 22 MB): 110 MB → flagged with `usual == 22 MB`;
    109 MB → nil.
  - `lastingBloatKeepsBeingFlagged`: simulate 12 backups (first 1_500 MB, then 3 at 15 MB, then 8 at 1_100 MB),
    each judged against `baseline` of the records before it: all 8 large ones flagged.
  - `aOneOffIsFlaggedOnce`: baseline 3 × 15 MB, then 900 MB (flagged), then 16 MB (nil).
  - `theBaselineSkipsRecordsWithoutAFigure`: `baseline` ignores records with nil `listingsStored`, non-backup
    operations, flagged ones and the first backup, and stops at 10.
- [ ] **Step 2: Decoding tests** in the run-state tests file: a `RunRecord` and a `PlanRunHistory` JSON written
  without the new keys decode (nil/false); a record with them round-trips; encoding a record whose fields are nil
  omits the keys.
- [ ] **Step 3: Run** `cd RestoreyCore && swift test --filter "ListingsGrowthTests|<the run-state test suite name>"`.
  Expected: build failure.
- [ ] **Step 4: Implement.** Add the fields to the initialisers with defaults (`nil`/`false`) so existing call sites
  compile unchanged; add the coding keys.
- [ ] **Step 5: Run** the same filter, then `cd RestoreyCore && swift test --filter RestoreyCoreTests`. Expected: PASS.
- [ ] **Step 6: Commit** `The rule for unusually large folder listings, and the fields that keep it`.

### Task 3: The runner measures each backup

**Files:**
- Modify: `RestoreyCore/Sources/AgentCore/PlanRunner+Backup.swift` (`backupSlot`),
  `RestoreyCore/Sources/AgentCore/RunnerDependencies.swift` (`listingsThresholds`)
- Create: `RestoreyCore/Sources/AgentCore/PlanRunner+Listings.swift`
- Test: `RestoreyCore/Tests/AgentCoreTests/ListingsRunnerTests.swift`

**Interfaces:**
- Consumes: Task 1 (`CachePacks`, `RepositoryConfig`, `BackupSummary.treeBlobs`), Task 2 (`ListingsGrowth`,
  the record and history fields).
- Produces: records with `listingsStored`, `listingsGrowth`, `isFirstBackup`; `history.repositoryID` kept.

- [ ] **Step 1: Write the failing tests** in `ListingsRunnerTests`, using real restic and a local repository the way
  `MarkedNotForBackupRunnerTests` does, with a temp cache directory in the runner's dependencies:
  - `aBackupRecordsTheListingsItStored`: first backup of a temp tree → `listingsStored > 0`, `isFirstBackup == true`,
    `listingsGrowth == nil`, `history.repositoryID` equals the `cat config` ID, and the run log has a line starting
    `Folder listings stored: `.
  - `theIDIsReadOnce`: a second backup runs no further `cat config` (count restic invocations by operation, as the
    existing runner tests do) and `isFirstBackup == false`.
  - `aReplacedRepositoryGivesNoFigure`: set `history.repositoryID` to a different 64-hex ID before a backup that adds
    folders → `listingsStored == nil` and `history.repositoryID == nil` afterwards; the next backup measures again.
  - `noFigureForABackupThatMadeNoSnapshot`: a backup that fails (repository folder removed) and one that ends
    `.unchanged` (`--skip-if-unchanged`) have `listingsStored == nil` and are not flagged.
  - `aFlaggedBackupIsStillASuccess`: `RunnerDependencies.listingsThresholds` (new, defaulting to
    `ListingsGrowth.Thresholds.standard`) set to `minimumBytes: 1, earlyBytes: 1, ratio: 1`; a second backup that adds
    folders is flagged. Assert the record has `listingsGrowth`, its outcome is `.success`, `lastSuccessAt` moved, the
    end ping is not `/fail`, and the forget step ran as it would have.
- [ ] **Step 2: Run** `cd RestoreyCore && swift test --filter ListingsRunnerTests`. Expected: FAIL.
- [ ] **Step 3: Implement** in `PlanRunner+Listings.swift`:
  - `func repositoryIDForListings(session:handle:trigger:) async -> String?` — `history.repositoryID`, else a
    `.catConfig` step with `recorded: false` and its stdout collected (`LineCollector`), parsed by
    `RepositoryConfig.id`, written to history; nil on any failure (logged once to `agent.log`, the backup goes on).
  - In `backupSlot`: before `runStep(.backup…)`, `before = CachePacks.list(dataFolder)` (nil ID → skip); after it,
    `after = CachePacks.list(dataFolder)`. Only when the outcome made a snapshot (`Self.madeSnapshot`) and both
    listings exist: `stored = storedBytes`; if `stored == 0 && summary.treeBlobs > 0`, record nil and clear
    `history.repositoryID`; otherwise set `listingsStored`, `isFirstBackup = (before history.lastSnapshotAt == nil)`,
    `listingsGrowth = ListingsGrowth.of(bytes:isFirstBackup:baseline: ListingsGrowth.baseline(before.recent), thresholds: deps.listingsThresholds)`; log the
    run-log line; for a flagged one, one `agent.log` line naming the plan, bytes and usual size. All before `commit`.
  - The `cat config` step runs inside the plan's repository queue turn, before the winding-down check that precedes
    restic, so it never delays a stop.
- [ ] **Step 4: Run** the filter. Expected: PASS. Then `scripts/ci.sh > <workspace>/ci.log 2>&1; tail -8
  <workspace>/ci.log`. Expected: `==> All CI checks passed`.
- [ ] **Step 5: Commit** `Each backup records the folder listings it stored and whether they are unusually large`.

### Task 4: Tell the person: History and the notification

**Files:**
- Modify: `RestoreyCore/Sources/RestoreyCore/Config/RunState.swift` (`AlertCondition.listingsGrowth`),
  `RestoreyCore/Sources/RestoreyCore/Alerts/AlertPolicy.swift` (`activeConditions`),
  `RestoreyCore/Sources/AgentCore/AlertContent.swift`,
  `RestoreyCore/Sources/RestoreyCore/App/HistoryPresentation.swift`, and wherever the menu/Overview list a plan's
  active alerts by condition (follow `backupFailed` through `grep -rn "backupFailed" RestoreyCore/Sources App`).
- Create: `RestoreyCore/Sources/RestoreyCore/App/ListingsGrowthText.swift` (the sentences)
- Test: `AlertPolicyTests`, `AlertContentTests`, `HistoryPresentationTests`, `RestoreyCoreTests/App/ListingsGrowthTextTests.swift`
- Docs: `README.md` (what a flagged backup means and what to do: look at Show Biggest Additions…, exclude the cause,
  then forget the bloated snapshots and prune to shrink the cache)

**Interfaces:**
- Consumes: Task 2 fields.
- Produces: `ListingsGrowthText.historyNote(_ growth: ListingsGrowth, locale: Locale) -> String`,
  `ListingsGrowthText.alertBody(_:locale:) -> String`; `AlertContent.listingsGrowth(plan:growth:locale:)`.

- [ ] **Step 1: Write the failing tests:**
  - `ListingsGrowthTextTests`: 1_100_000_000 with usual 18_000_000 → `Folder listings 1.1 GB, about 61 times the
    usual 18 MB` (61 = round(61.1)); usual nil → `Folder listings 1.1 GB, unusually large for this plan`; the alert
    bodies per Global Constraints.
  - `AlertPolicyTests`: `listingsGrowth` raised when the newest backup record with `listingsStored` has
    `listingsGrowth`; cleared when the newest such record has none; a newer backup with nil `listingsStored` neither
    raises nor clears; it is not a failure verdict (`backupFailed` not raised, `lastSuccessAt` untouched).
  - `AlertContentTests`: title `Unusually large backups — Home`, `playsSound == true`, identifier per plan and
    condition like the other alerts.
  - `HistoryPresentationTests`: a success record with `listingsGrowth` → `kind == .warning`, outcome `Backed up`,
    `note` the history sentence; the Biggest Additions link unchanged; a record with `shrink` and `listingsGrowth`
    shows the shrink sentence first, then the listings note, joined as the file joins notes.
- [ ] **Step 2: Run** `cd RestoreyCore && swift test --filter "ListingsGrowthTextTests|AlertPolicyTests|AlertContentTests|HistoryPresentationTests"`.
  Expected: FAIL.
- [ ] **Step 3: Implement**, following how `backupFailed` and `shrink` are carried through. Every `switch` over
  `AlertCondition` gets the new case (the compiler lists them).
- [ ] **Step 4: Run** the filter, then `scripts/ci.sh > <workspace>/ci.log 2>&1; tail -8 <workspace>/ci.log`.
  Expected: PASS, `==> All CI checks passed`.
- [ ] **Step 5: Commit** (with the README) `History and a notification for backups with unusually large folder listings`.

### Task 5: The cache size in Diagnostics

**Files:**
- Modify: `RestoreyCore/Sources/RestoreyCore/XPC/Messages.swift` (`AgentStatus.resticCacheBytes: Int64?`, omitted
  when nil), the agent's status builder (`AgentState+Status.swift`), the place a run ends in the agent,
  `RestoreyCore/Sources/RestoreyCore/App/MenuLayout.swift` (`MenuDiagnostics`), `App/` where `MenuDiagnostics` is built.
- Create: `RestoreyCore/Sources/AgentCore/CacheSizeMeter.swift`
- Test: `RestoreyCoreTests/App/MenuLayoutTests.swift`, `AgentCoreTests/CacheSizeMeterTests.swift`, the XPC message
  decoding tests.
- Docs: `README.md` Diagnostics section.

**Interfaces:**
- Consumes: Task 1 `CachePacks.list` (sum of all sizes, for the whole cache directory).
- Produces: `actor CacheSizeMeter { init(directory: URL, now: @Sendable () -> Date); func measureIfDue() async;
  var bytes: Int64? }` — measures at most once an hour (first call always measures); `MenuDiagnostics.cacheBytes:
  Int64?`, `MenuDiagnostics.cacheLine: String`.

- [ ] **Step 1: Write the failing tests:**
  - `CacheSizeMeterTests`: first call measures a temp folder (sum of its files); a second call 30 min later (manual
    clock, `TestSupport/ManualClock.swift`) doesn't re-measure after a file is added; 61 min later it does.
  - `MenuLayoutTests`: `cacheLine` is `restic cache: 38 GB` for 38_000_000_000 and `restic cache: not measured yet`
    for nil; the line appears in the Diagnostics rows after the agent line and in `text(_:)` after `agentLine`.
  - Messages: an `AgentStatus` without `resticCacheBytes` decodes; with it round-trips.
- [ ] **Step 2: Run** `cd RestoreyCore && swift test --filter "CacheSizeMeterTests|MenuLayoutTests|<messages suite>"`.
  Expected: FAIL.
- [ ] **Step 3: Implement.** The agent calls `measureIfDue()` after each run's record is committed (off the
  repository queue, never before restic starts) and puts `bytes` in every status it sends.
- [ ] **Step 4: Run** the filter, then `scripts/ci.sh > <workspace>/ci.log 2>&1; tail -8 <workspace>/ci.log`.
  Expected: PASS, `==> All CI checks passed`.
- [ ] **Step 5: Commit** (with the README) `Diagnostics shows the size of restic's cache`.
