# Marked items skipped by restic — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** restic itself skips items carrying Time Machine's mark as it walks. The agent stops asking Spotlight before
each backup.

**Architecture:**
- A reject function in Restorey's restic patch (`0.20.0-restorey.2`), switched on by environment variables. It reads
  the "Back up anyway" list from a file the agent writes and appends each skipped path to a report file.
- `ResticInvocation` sets the variables.
- `PlanRunner` writes the two files, counts the report, and drops the Spotlight look, its deadlines and
  `lastMarkedItems`.

**Tech Stack:** Go (the restic 0.20.0 source, patched by `scripts/fetch-binaries.sh`), Swift 6.4, Swift Testing,
SPM (RestoreyCore, AgentCore).

**Spec:** `docs/superpowers/specs/2026-11-27-marked-items-in-restic-design.md`

## Global Constraints

- Attribute name `com.apple.metadata:com_apple_backup_excludeItem`. "Marked" is the value `com.apple.backupd`, either
  as a binary plist whose top object is that ASCII string, or as those exact bytes. Anything else, and any read error,
  is not marked.
- Variables:
  - `RESTIC_BACKUP_SKIP_MARKED=1`;
  - `RESTIC_BACKUP_MARKED_KEEP_FILE` (NUL-terminated absolute paths);
  - `RESTIC_BACKUP_MARKED_REPORT_FILE` (restic appends NUL-terminated paths, opened `O_WRONLY|O_APPEND`, never
    created).
- restic version string `0.20.0-restorey.2`, and patch file `patches/restic-0.20.0-restorey.2.patch`, which
  replaces `.1`.
- A source itself is never skipped. A "Back up anyway" entry keeps the item when it is the item, inside it, or holds
  it.
- Never run restic against the owner's B2 repository. Tests use local repositories only.
- No CPU-load or stress tests on the owner's Mac.
- Australian English in every log line and doc.
- Docs updated in the commit that changes the behaviour (README, design spec §5 "Items apps mark as not for backup",
  THIRD_PARTY_NOTICES).
- Commits carry no Co-Authored-By or Claude-Session lines.
- `TODO.md` is never added.

## Review Focus

1. **A marked folder that is also the backup's source:** it must be backed up whole. Pinned by
   `aMarkedSourceIsBackedUpWhole` (Task 2).
2. **A "Back up anyway" entry above a marked item, and one inside a marked folder:** both items are backed up.
   Pinned in Go (Task 1) and real restic (Task 2).
3. **A path containing a newline in the keep file:** it is honoured, since NUL is the only separator. Pinned by
   `TestMarkedKeepFileAllowsNewlines` (Task 1).
4. **The report file can't be written:** one warning, the skip still happens, and the backup succeeds. Pinned by
   `TestMarkedReportWriteFailureStillSkips` (Task 1).
5. **The agent can't write the keep file:** the backup runs without the skip variables, ERROR is logged and the
   outcome is unaffected. Pinned by `aKeepFileThatCantBeWrittenBacksUpEverything` (Task 3).

---

### Task 1: restic patch `0.20.0-restorey.2`

**Files:**
- Modify: `patches/restic-0.20.0-restorey.1.patch`. Rename it with `git mv` to
  `patches/restic-0.20.0-restorey.2.patch`, then extend it. The diffs are made against the verified
  `restic-0.20.0.tar.gz` source tree.
  - `internal/archiver/exclude.go`: new `RejectMarkedNotForBackup`.
  - `internal/archiver/exclude_marked_test.go`: new.
  - `cmd/restic/cmd_backup.go`: register in `collectRejectFuncs`.
  - `internal/global/global.go`: `Version = "0.20.0-restorey.2"`, with the comment naming both changes.
- Modify: `scripts/fetch-binaries.sh:16`, so `RESTIC_VERSION="${RESTIC_UPSTREAM_VERSION}-restorey.2"`. Also run
  `go test ./internal/archiver -run Marked -count=1` in the patched source before `go build`; a failure exits
  non-zero.
- Modify: `scripts/verify-bundle.sh:151`, to expect `restic 0.20.0-restorey.2`.
- Modify: `THIRD_PARTY_NOTICES:5-6` and `README.md:154-160`: two changes, the new version, and what the second one
  does.

**Interfaces:**
- Produces, in Go:
  - `func RejectMarkedNotForBackup(keep []string, report io.Writer, warnf func(string, ...any)) (RejectFunc, error)`
  - `func isTimeMachineExclusionValue(b []byte) bool`
  - `func readNULPaths(r io.Reader) ([]string, error)`
- Produces, for later tasks: the three variable names and file formats in Global Constraints.

- [ ] **Step 1: Write the failing Go tests** in `internal/archiver/exclude_marked_test.go`, using `t.TempDir()` and
  `xattr.LSet` (`github.com/pkg/xattr`, already a dependency).
  - `TestTimeMachineExclusionValue`:
    - true for the hex `62706c69737430305f1011636f6d2e6170706c652e6261636b757064080000000000000101000000000000000100000000000000000000000000000001c`
      (from a real file, 27 Nov 2026);
    - true for the raw bytes `com.apple.backupd`;
    - false for the `com.apple.MobileBackup` plist, hex
      `62706c69737430305f1016636f6d2e6170706c652e4d6f62696c654261636b7570080000000000000101000000000000000100000000000000000000000000000021`;
    - false for `com.apple.backupdX`, the empty slice, a plist truncated by one byte, and a plist whose
      offset-table offset points past the end.
  - `TestRejectMarked`:
    - the tree is `src/{plain.txt, marked.txt, mobile.txt, dir/, dir/inner.txt, kept/, kept/x.txt, holder/, holder/wanted/w.txt, holder/other.txt}`;
    - marks with the backupd value: `marked.txt`, `dir`, `kept`, `holder`;
    - `mobile.txt` gets the MobileBackup value;
    - keep list: `src/kept/x.txt`, `src/holder/wanted`;
    - expect the reject function to return true for `marked.txt` and `dir`, and false for `plain.txt`,
      `mobile.txt`, `kept` (holds an entry), `kept/x.txt` and `holder` (holds an entry);
    - the report holds `src/marked.txt\x00src/dir\x00` in call order. Absolute paths are used throughout.
  - `TestMarkedKeepFileAllowsNewlines`: `readNULPaths` of `"/a\nb\x00/c\x00"` is `["/a\nb", "/c"]`. A
    trailing entry with no NUL is an error.
  - `TestMarkedReportWriteFailureStillSkips`: given a writer that always errors, the reject function still returns
    true for a marked file, and `warnf` is called exactly once across two skips.
  - `TestMarkedSymlinkNotFollowed`: a link to a marked file isn't rejected; the link itself carries no attribute.

- [ ] **Step 2: Run the tests to make sure they fail.** In the patched source tree from Step 1's working copy, run
  `go test ./internal/archiver -run Marked -count=1`. Expected: build failure, `undefined: RejectMarkedNotForBackup`.

- [ ] **Step 3: Implement the Go code.**
  - `isTimeMachineExclusionValue`: if `b` equals `com.apple.backupd`, true. Otherwise require the `bplist00` header
    and at least 8+32 bytes, then read the 32-byte trailer, all big-endian:
    - bytes 6–7 are `offsetIntSize` and `objectRefSize`;
    - `numObjects` is at 8, `topObject` at 16, and `offsetTableOffset` at 24.

    Next:
    - read the top object's offset (`offsetIntSize` bytes at `offsetTableOffset + topObject*offsetIntSize`), with
      every index bounds-checked against `len(b)`;
    - the object's marker high nibble must be `0x5` (ASCII string);
    - the low nibble is the length, and `0xF` means an int object follows (marker `0x1n`, then `2^n` bytes of
      length);
    - the string bytes must equal `com.apple.backupd`.

    Any check failing means false.
  - `RejectMarkedNotForBackup`: clean every keep path with `filepath.Clean`. Build two sets, the entries and every
    ancestor of every entry.

    For an item:
    - `xattr.LGet(item, name)` failing means false;
    - otherwise, if the value isn't marked, false;
    - otherwise, if the item is in either set or has an ancestor in the entries, false;
    - otherwise, write `item + "\x00"` to `report` under a `sync.Mutex` (on the first write error, call `warnf`
      once), log it to debug, and return true.

    `report` may be nil.
  - `cmd_backup.go`: in `collectRejectFuncs`, when `os.Getenv("RESTIC_BACKUP_SKIP_MARKED") == "1"` and neither
    `opts.Stdin` nor `opts.StdinCommand` is set:
    - read the keep file named by `RESTIC_BACKUP_MARKED_KEEP_FILE` (unset means an empty list; an unreadable or
      malformed file returns the error, so the backup fails rather than skip a "Back up anyway" item);
    - open `RESTIC_BACKUP_MARKED_REPORT_FILE` with `os.OpenFile(path, os.O_WRONLY|os.O_APPEND, 0)` (unset means no
      report; an open failure means one `warnf` and no report);
    - append the function.

- [ ] **Step 4: Run the tests to make sure they pass.** Write the patch with `diff -ruN` from a pristine extract to
  the working copy, covering only the four files, with `a/` and `b/` prefixes. Then run
  `rm -f vendor/restic vendor/restic.patch.sha256 && scripts/fetch-binaries.sh`. Expected: the go test lines say
  `ok`, and the build ends with `restic 0.20.0-restorey.2 compiled with go…`. Also run `scripts/verify-bundle.sh`
  on a built app if one is present; otherwise grep for the expected string.

- [ ] **Step 5: Commit.**

```bash
git add patches scripts/fetch-binaries.sh scripts/verify-bundle.sh THIRD_PARTY_NOTICES README.md
git commit -m "restic 0.20.0-restorey.2: skip items marked not for backup as the backup walks"
```

### Task 2: `ResticInvocation` passes the skip; real-restic acceptance

**Files:**
- Modify: `RestoreyCore/Sources/RestoreyCore/Restic/ResticInvocation.swift`.
  - In `ResticContext`, replace `notForBackupExcludeFile: URL?` with `markedKeepFile: URL?` and
    `markedReportFile: URL?`, and update the `init` parameters to match.
  - Remove line 243's `--exclude-file`.
  - Near line 298, for `.backup`, when `plan.skipsItemsMarkedNotForBackup` and both URLs are non-nil, set
    `RESTIC_BACKUP_SKIP_MARKED=1`, `RESTIC_BACKUP_MARKED_KEEP_FILE=<keep.path>` and
    `RESTIC_BACKUP_MARKED_REPORT_FILE=<report.path>`.
  - Add the three names to the protected names list at line 376, so a raw repository's environment can't set them.
- Modify: `RestoreyCore/Sources/RestoreyCore/Restic/MarkedNotForBackup.swift`.
  - Remove `ExcludeFile`, `excludeFile`, `excludeLine` and `maxLineBytes`.
  - Add `public static func keepFileData(_ backUpAnyway: [String]) -> Data`, the trimmed, absolute paths, each
    followed by a NUL, in the given order.
  - Add `public static func reportedPaths(_ data: Data) -> [String]`: NUL-split, empty entries dropped, a trailing
    entry with no NUL dropped.
  - Update the type's doc comment to the new flow.
- Test: `RestoreyCore/Tests/RestoreyCoreTests/Restic/ResticInvocationTests.swift`.
- Test: `RestoreyCore/Tests/RestoreyCoreTests/Restic/ResticInvocationAcceptanceTests.swift`. Replace
  `theNotForBackupExcludeFileMatchesExactlyUnderRealRestic`.

**Interfaces:**
- Consumes: Task 1's variables and formats.
- Produces: `ResticContext.markedKeepFile`, `ResticContext.markedReportFile`,
  `MarkedNotForBackup.keepFileData(_:)`, `MarkedNotForBackup.reportedPaths(_:)`.

- [ ] **Step 1: Write the failing tests.**
  - `ResticInvocationTests.aBackupSkippingMarkedItemsSetsTheThreeVariables`:
    - with both URLs, a backup's environment has the three values above;
    - every other op has none of them;
    - with `skipsItemsMarkedNotForBackup = false`, or either URL nil, a backup has none;
    - `--exclude-file` appears in no argument;
    - a raw repository whose `rawEnvironment` sets `RESTIC_BACKUP_SKIP_MARKED=0` still gets `1` when the skip is on,
      and nothing when it is off.
  - `MarkedNotForBackupTests.keepFileDataEndsEachPathWithNUL`: `["/a/", "/b\nc"]` encodes as `"/a\0/b\nc\0"`.
  - `MarkedNotForBackupTests.reportedPathsSplitsOnNULAndDropsAPartialLast`: `"/x\0/y\0/z"` decodes as
    `["/x", "/y"]`.
  - `ResticInvocationAcceptanceTests.markedItemsAreSkippedByTheVendoredRestic`:
    - the same tree as Task 1's `TestRejectMarked`, built with `setxattr`;
    - the backupd value is `PropertyListSerialization.data(fromPropertyList: "com.apple.backupd", format: .binary, options: 0)`;
    - MobileBackup is made the same way;
    - one extra file, `raw.txt`, is marked with the raw bytes;
    - the keep and report files are written by the test (the report empty, 0600);
    - back up to a local repository and list the latest snapshot with `restic ls latest --json`.

    Expected:
    - paths present: `plain.txt`, `mobile.txt`, `kept/x.txt`, `holder/wanted/w.txt`;
    - paths absent: `marked.txt`, `raw.txt`, `dir`, `dir/inner.txt`, `holder/other.txt`;
    - `reportedPaths(report)` as a set is `{marked.txt, raw.txt, dir, holder/other.txt}`, as absolute paths.

    The same tree with the skip off has every path.
  - `ResticInvocationAcceptanceTests.aMarkedSourceIsBackedUpWhole`: the source folder itself carries the mark, with
    a file in it; the snapshot has the file, and the report is empty.

- [ ] **Step 2: Run the tests to make sure they fail.** Run
  `cd RestoreyCore && swift test --filter "aBackupSkippingMarkedItems|keepFileData|reportedPaths|markedItemsAreSkippedByTheVendoredRestic|aMarkedSourceIsBackedUpWhole"`.
  Expected: they fail to compile on the missing members. Then add the members with empty bodies and run again.
  Expected: assertion failures, with no paths skipped.

- [ ] **Step 3: Implement** the invocation and the two `MarkedNotForBackup` functions as specified.

- [ ] **Step 4: Run the tests to make sure they pass.** Run the same filter. Expected: PASS. Then run the
  RestoreyCore suite: `cd RestoreyCore && swift test --filter RestoreyCoreTests`. Expected: everything passes, after
  removing tests of the deleted `excludeLine` and `excludeFile` (list them in the commit message).

- [ ] **Step 5: Compare snapshots with the old way, once.** Before deleting `excludeFile`, keep a copy of the old
  acceptance helper in a scratch test, and back up the Step 1 tree twice:
  - once with the old `--exclude-file` list made by `collapse` from the marked paths, with the skip off;
  - once with the skip on.

  Assert that the two `restic ls` path sets are equal. Record the result in the ledger, then delete the scratch test.

- [ ] **Step 6: Commit.**

```bash
git add RestoreyCore/Sources/RestoreyCore/Restic RestoreyCore/Tests/RestoreyCoreTests
git commit -m "Backups pass items marked not for backup to restic's own check instead of an exclude list"
```

### Task 3: Agent writes the files, counts the report, drops the Spotlight look

**Files:**
- Modify: `RestoreyCore/Sources/AgentCore/PlanRunner+Backup.swift`.
  - Replace `notForBackupList(plan:)` (lines 278–345), `stillMarked`, `fallbackWords` and `seconds` (if unused),
    `loggedStuckLook` and `loggedUnrepresentable` with
    `private func markedItemFiles(plan: Plan) -> (keep: URL, report: URL)?`.
  - It returns nil when the plan doesn't skip marked items.
  - Otherwise it writes, in `deps.notForBackupDirectory` (0700), `<plan id>-keep` with `keepFileData(plan.backUpAnyway)`
    and an empty `<plan id>-report`, both through `PrivateFile.write`.
  - On any error it logs `"\(error), so this backup of plan \(id) includes the items apps mark as not for backup"`
    at ERROR (`deps.agentLog`) and returns nil.
  - At lines 126–145, set `backupSession.context.markedKeepFile` and `markedReportFile`. After restic ends, read the
    report: `markedNotForBackupSkipped = reportedPaths(data).count` when `savedData(outcome)` and the files existed.
    Then remove both files on every path, the winding-down early return included.
  - The run log gets one INFO line when the count is above zero. Example:
    `Skipped 3 items apps mark as not for backup: ~/Library/Caches/x, …`, with the first 10 paths through
    `MarkedNotForBackupText.displayPath(_, home:)` and `, and N more` after 10.
- Modify: `RestoreyCore/Sources/AgentCore/RunnerDependencies.swift`. Remove `markedItems`, `markedItemsDeadline`
  and `markedItemsFirstDeadline`, and update the `notForBackupDirectory` doc comment.
- Modify: `RestoreyCore/Sources/RestoreyCore/Config/RunState.swift`. Remove `lastMarkedItems`, its key and decode,
  and `LastMarkedItems`. A `state.json` that still has the key must decode.
- Modify: `Agent/` wherever `markedItems:` is passed to `RunnerDependencies`; find it with `grep -rn markedItems Agent`.
- Modify: `RestoreyCore/Tests/AgentCoreTests/Support/RunnerFixture.swift`. Remove the three parameters.
- Rewrite: `RestoreyCore/Tests/AgentCoreTests/MarkedNotForBackupRunnerTests.swift`. The fixture marks files with
  `setxattr` and real restic runs.
- Modify: `docs/superpowers/specs/2026-11-09-restorey-design.md`, the §5 "Items apps mark as not for backup" bullets
  "Before each backup", "Collapsed", "Passed to restic", "Bound" and "Cost". Rewrite them to the new flow, dated
  27 Nov 2026 and citing the new spec. "Recorded and shown" changes only in what the count counts.
- Modify: `README.md`, its marked-items paragraph.

**Interfaces:**
- Consumes: `ResticContext.markedKeepFile` and `markedReportFile`; `MarkedNotForBackup.keepFileData(_:)` and
  `reportedPaths(_:)` (Task 2).
- Produces: no public API.

- [ ] **Step 1: Write the failing tests** in `MarkedNotForBackupRunnerTests`. In the fixture source:
  - mark `cache` (holding `b.txt` and `inner/c.txt`) with the backupd value;
  - leave `keep/a.txt` unmarked.

  The tests:
  - `markedItemsAreSkippedCountedAndTheirFilesRemoved`:
    - the outcome is success, `markedNotForBackupSkipped == 1` and the history record keeps 1;
    - the latest paths contain `keep/a.txt` and nothing under `cache`;
    - `deps.notForBackupDirectory` holds no files afterwards;
    - the run log contains `Skipped 1 items apps mark as not for backup: ` and `RESTIC_BACKUP_SKIP_MARKED=1`, and
      doesn't contain `--exclude-file`.

    If "1 items" reads badly, the line uses "1 item" for one and "N items" otherwise, and the assertion uses
    "Skipped 1 item apps mark".
  - `aPlanThatIncludesThemPassesNothingAndRecordsNothing`: the switch is off; `cache/b.txt` is in the snapshot, the
    count is nil, and the log has no `RESTIC_BACKUP_SKIP_MARKED`.
  - `aBackUpAnywayEntryIsBackedUpAndTheCountIsZero`: `backUpAnyway = [<source>/cache]`. `cache/b.txt` is in the
    snapshot and the count is 0.
  - `theFilesAreRemovedAfterAFailure` and `theFilesAreRemovedAfterAnInterruption`: same shape as the existing tests
    of those names.
  - `aKeepFileThatCantBeWrittenBacksUpEverything`: `notForBackupDirectory` is a path under a read-only (0500) folder.
    The outcome is success, `cache/b.txt` is in the snapshot, the count is nil, and the agent log has the ERROR line.
  - `aStateFileWithTheOldLastListStillLoads`: a `state.json` with a `lastMarkedItems` entry decodes. Place this in
    `RunStateTests` if that suite exists.
  - Keep `aListLeftByAnAgentThatDiedIsRemovedAtTheNextStart`, renamed
    `filesLeftByAnAgentThatDiedAreRemovedAtTheNextStart`, with the new file names.

  Delete the Spotlight-only tests: `aLookThatGivesUp…`, `aPlanWithNoListYet…`, `anItemThatLostItsMark…`,
  `aLookThatWorksReplaces…`, `aFailedLook…` and `aHungSpotlight…`.

- [ ] **Step 2: Run the tests to make sure they fail.** Run
  `cd RestoreyCore && swift test --filter MarkedNotForBackupRunnerTests`. Expected: they fail. The count comes out
  nil, or the log line is missing.

- [ ] **Step 3: Implement** the runner, dependency and state changes as specified.

- [ ] **Step 4: Run the tests to make sure they pass, then run full CI.** Run
  `cd RestoreyCore && swift test --filter MarkedNotForBackupRunnerTests`. Expected: PASS. Then run
  `scripts/ci.sh > <workspace>/ci.log 2>&1; tail -8 <workspace>/ci.log`. Expected: `==> All CI checks passed`.

- [ ] **Step 5: Update the docs** (design §5 and README) as listed under Files.

- [ ] **Step 6: Commit.**

```bash
git add RestoreyCore Agent docs/superpowers/specs/2026-11-09-restorey-design.md README.md
git commit -m "Agent: no Spotlight look before backups; restic skips marked items and reports them"
```

### After the tasks (controller, not a task)

- Ask the owner before installing build 849 (`BUILD_NUMBER=849 scripts/install-dev.sh` from the worktree). Before
  installing, check that no restic is running.
- On the next backup, read its run log:
  - there's a `Skipped N items` line, and N is in the hundreds;
  - no DuetExpertCenter, `milod` or Infuse lines in the errors;
  - the time is back near 6–15 minutes.

  If the DuetExpertCenter files still fail, take the spec's fallback, a default exclusion for that folder, to the
  owner.
