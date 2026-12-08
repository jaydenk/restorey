# Fix pass after the final review (restore-browse)

Status: DONE. CI passed on the first run; no second commit.

Commit: b2cb338 "Review fixes: tickability follows the whole path; Pause and Cancel Backup leave a contents read alone;
a listing line that can't be read fails the read; the window's read is keyed by plan and backup; the restore check is
cheap". No attribution lines.

## How RED was shown

The new tests use some new API (`RestoreSelection.checked`/`Refusal`, `LsNode.read`/`Line`,
`RestoreBrowser.problem(for:)`, `folderAboveCantTickReason`, `Problem.unsafeName`/`.notRestorable`). The API was first
added as stubs that kept the old behaviour, so the tests compiled and failed on behaviour, not on missing symbols. I2
was implemented before its tests ran, so its source change was reverse-applied (`git apply -R`), the new tests run and
seen failing, then re-applied.

## 1. (I1) Tickability follows the whole path

- `BackupTree` works out a `tickable` column in `init`: the parent's bit AND the entry's own name check (the
  same rule as before: non-empty, no C0/DEL/C1 control). `canTick` reads it; no walk up per query.
- `Ticks.untick` now refuses an entry that can't be ticked by itself (giving way to its siblings would name paths
  restic can't carry). With that, every root is path-tickable, so the roll-up ("every tickable child ticked is the
  folder") and the expansion on unticking (inserting only tickable siblings) hold unchanged. `carried(from:to:)` and
  `arrived` already used `canTick`; identical paths have identical names, so they are unaffected.
- Row: an entry whose folder can be ticked keeps "This name holds a character…Tick the folder it's in"; one whose
  folder can't (a clean name, or a bad name, inside a badly named folder) says "A folder above this one has a name
  holding a character restic's command line can't carry safely. Tick a folder above that one to restore it."
- `RestoreSelection.checked(snapshotID:paths:)` returns why it refused (`notASnapshotID`, `tooManyItems`,
  `notAPath`, `unsafeCharacter`, `inside`, `patternsTooLong`); `init?` wraps it. `RestoreBrowser.problem(for:)`
  maps only the two size refusals to `.tooManyItems`; `unsafeCharacter` gets `.unsafeName` and the others
  `.notRestorable`, each with its own sentence.

Tests:
- `BackupTreeTests/anEntryInsideAFolderWithAControlCharacterCantBeTickedByItself`: RED (canTick true for
  `x.txt`, `deeper`, `y.txt`; ticking `x.txt` took; roll-up/selection named `\n` paths) → GREEN.
- `RestoreBrowserTests/anEntryInsideAFolderThatCantBeTickedHasNoBoxAndSaysWhy`: RED (row had a box; ticking it gave
  `.failure(.tooManyItems)`) → GREEN.
- `RestoreBrowserTests/aSelectionRefusedForAnotherReasonThanItsSizeHasItsOwnSentence`: RED (stub mapped everything to
  `.tooManyItems`) → GREEN.
- `RestoreSelectionTests/aRefusalSaysWhy`: RED (stub said `.tooManyItems` for every refusal) → GREEN.

## 2. (I2) Pause and Cancel Backup leave a contents read alone

- `readIndex` no longer puts its handle in `measurementHandles`. `indexRead` (which already held the handle for the
  whole read) is its registration, as `restoreHandles` is for restores.
- `interruptAll` includes `indexRead?.handle` (system stop). New `PlanRunner.stopIndexing(planID:)` is called by
  `AgentState.deletePlan` beside `stopMeasurement`/`stopRestore`; the delete still waits through the state's
  `measuring` registration, which the read keeps (`beginMeasurement`/`endMeasurement`), and so does a drain.
- `interrupt(planID:)` and `cancel(planID:)` no longer see the read, so Cancel Backup with only a read running returns
  `.nothingToCancel`.

Tests:
- `IndexRunnerTests/pauseBackupsAndCancelBackupLeaveARead`: RED with the fix reversed ("Expectation failed:
  cancelled.outcome == .nothingToCancel"; "Caught error: Restorey couldn't read this backup's contents: Cancelled")
  → GREEN.
- `IndexRunnerTests/theSystemStopStopsAReadAndADrainWaitsForOne`: a guard; passes before and after (the system stop
  and the drain already worked; this keeps them working once the handle moved).
- Existing `deletingThePlanStopsAReadAndRemovesItsListings` still passes (delete now reaches the read via
  `stopIndexing`).

## 3. A listing line that can't be read fails the read

Rule chosen, from restic 0.20.0's actual output (`ls.ndjson`: one `"struct_type":"snapshot"` line first, then only
`"struct_type":"node"` lines), confirmed in restic v0.20.0's source (`cmd/restic/cmd_ls.go`, `jsonLsPrinter`:
`Snapshot` encodes one snapshot object, `NodeOutput` one node object each with `mtime` always present, `LeaveDir` and
`Close` print nothing; `json.Encoder` ends each with a newline), and from the drain (which hands on an empty last line
when output ends with a newline):
- skipped: blank lines (only spaces, tabs, CR), and a snapshot line only if it is the first non-blank line;
- written: a node line that reads whole;
- anything else fails the read (`IndexSink.failed`), so no listing is written: a node cut short or missing
  name/type/path/mtime, an unreadable value, an object with another `struct_type` or none, a second snapshot line,
  text after the closing brace, or anything that isn't an object.
`LsNode.read(_:) -> Line` (`.entry`, `.snapshot`, `.blank`, `.unreadable`) does the classifying; `entry(fromLine:)`
is now a wrapper over it.

Tests:
- `IndexStoreTests/aNodeLineThatCannotBeReadFailsTheReadAndTheSnapshotLineAndBlankLinesDoNot`: RED (broken node,
  a non-node object and a late snapshot line were all dropped silently: `failed` false) → GREEN. (Lines inline, in
  restic 0.20.0's shape; the `Fixtures` helper isn't in AgentCoreTests.)
- `LsNodeTests/eachLineIsANodeTheSnapshotLineBlankOrUnreadable`: RED (stub had no snapshot/blank) → GREEN, run over
  the real fixture.

## 4. The window's read keyed by plan and backup

- `RestoreFilesView`: `.task(id: ContentsRequest(planID:snapshotID:))`.
- `RestoreBrowser.Contents` gains `.notAsked`, the initial state; only `backupChanged(to:)` makes it `.reading`.
  `progressText` is nil for it, so a browser nobody asked the agent about never says "Reading…". The view shows
  nothing for it (the moment between choosing a plan and its backup being asked about).

Test: `RestoreBrowserTests/aBrowserNotYetAskedForABackupIsNotReading`: RED (a fresh browser was `.reading`, and
`progressText(nil)` gave "Reading this backup's contents…") → GREEN. The view key itself can't be unit-tested; the
app builds (`xcodebuild … Debug … CODE_SIGNING_ALLOWED=NO`: BUILD SUCCEEDED).

## 5. The restore check is cheap

- `RestoreBrowser` keeps `tickedSelection`, recomputed (`refreshSelection`) only in `backupChanged`, `arrived`,
  `failed` and `toggle`; `selection(snapshotID:)` returns it. The recompute checks `ticks.isEmpty` and
  `ticks.count > itemLimit` (O(1)) before building any path; `RestoreSelection.checked` also checks the count before
  walking paths.
- `RestoreFilesModel` is unchanged: its `formSelection` calls `browser.selection`, which is now a stored value.

Test: `RestoreBrowserTests/whetherRestoreCanBePressedIsCheapOnEveryRender`: RED (debug build: 200 asks over the
limit with 49,999 roots took 20.0 s; 2,000 asks at 1,000 roots took 15.2 s; bound 0.5 s each) → GREEN. It is a timing
test, but the gap is about 40x on the slow side and the fixed path is a stored-value read.

## 6. Documents

- README "The backup listings": listings of tidied-away backups go when Restore Files next fetches the plan's list,
  not when the backup is forgotten (never opened: they stay until the 2 GB limit); and the app never reads the key,
  though it could, since the app and the background process share a Keychain access group.
- CHANGELOG Security: the same, accurately.
- Design doc: dated "As built (8 Dec 2026, after the final review)" notes under "Whole or absent" (item 3), "Reading a
  backup's contents" (item 2) and "The window" (items 1, 4, 5).

## Found, not fixed

- `PlanRunner+SnapshotList.swift:21` registers the list-of-backups fetch in `measurementHandles` too, so Pause Backups
  and Cancel Backup also stop a list Restore Files is fetching, and Cancel Backup with only that running reports it
  stopped a run. Same shape as I2; outside the lines changed here.
- The other half of Minor 2: `Ticks.state(of:)` is O(roots) per visible row for a row that isn't ticked
  (`roots.contains { isInside }`), so with tens of thousands of roots each row costs a scan. Not asked for; deferred
  with the other Minors.
- `LsNode.read` now also refuses text after an object's closing brace (it was ignored before); restic prints none.

## CI

`scripts/ci.sh` on b2cb338, first run, exit 0:

```
Test run with 1692 tests in 119 suites passed after 24.805 seconds with 1 known issue.
Test run with 584 tests in 39 suites passed after 456.649 seconds.
Test run with 2 tests in 1 suite passed after 0.211 seconds.
Test run with 7 tests in 3 suites passed after 0.164 seconds.
Test run with 7 tests in 3 suites passed after 0.164 seconds.
==> All CI checks passed
```
