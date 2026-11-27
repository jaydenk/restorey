# Items marked not for backup, skipped by restic itself — design

27 Nov 2026. Owner chose this fix on 27 Nov 2026 ("proceed with your recommended fix").

## Why

Restorey honours Time Machine's per-item exclusion attribute
(`com.apple.metadata:com_apple_backup_excludeItem`, value `com.apple.backupd`; design §5, "Items apps mark as not
for backup"). It does so today by asking Spotlight for the marked items before each backup and passing them to restic
as `--exclude-file` patterns. Two faults came out of the 26–27 Nov backups:

1. **The list depends on Spotlight answering in time.** The 22:00Z backup on 26 Nov found Spotlight slower than 10 s,
   and the fallback (re-checking the last list's 1,155 paths, bounded by the same 10 s) also ran out of time. The
   backup then included every marked item: 257,747 extra files, 6.2 GB, 44 min instead of 6–15, and 4 marked files
   macOS refused to open ("6 files couldn't be read"). The log blamed "no earlier list", which was wrong.
2. **Spotlight doesn't index every mark.** `~/Library/DuetExpertCenter/_ATXAppLaunchLocation` and
   `ATXAppPredictionMicroLocation` carry the attribute (`xattr` shows it), but `mdls` gives `(null)` for it, so no
   Spotlight look will ever list them. They are the "2 files couldn't be read" warning seen since 23 Nov, whenever
   they changed since the last backup.

Time Machine has neither problem because it reads the attribute on each item as it walks. restic can do the same.

## Goals

- Every backup skips exactly the items carrying Time Machine's mark, whatever state Spotlight is in.
- The current rules stay: a source itself is never skipped; "Back up anyway" covers its entry and everything under
  it, and a marked folder holding such an entry is not skipped; the switch per plan still turns it all off.
- No time bound, no fallback, no list to go stale: the check is made when restic reaches the item.

## Non-goals

- The app's Folders tab and its "Not for backup" sheet keep using Spotlight to *show* the list (they need it before
  any backup, and speed doesn't matter there). Changing them is out of scope.
- No proposal upstream (the restic patch is ours, as for `RESTIC_BACKUP_EXCLUDE_XATTR`).

## Anti-goals

- A backup that skips something the person ticked "Back up anyway" for.
- A backup that fails because of the check: any error reading the attribute means "not marked" (backed up, the safe
  direction, as today).

## Approaches considered

1. **Skip marked items in restic's walk (chosen).** A reject function in restic, like `--exclude-cloud-files`.
   Fixes both faults at the cause, removes Spotlight from the backup path, and drops the ~1,000 literal patterns
   restic matched against every path (design §5 measured about 400 instructions per path per pattern, about
   40 CPU-seconds per home-folder backup). Cost: a larger restic patch, and one `getxattr` per item walked.
2. **Fix the fallback only.** Use the last list even when its re-check is slow, and correct the log line. Ends the
   44-minute runs, but keeps the time bounds and leaves the items Spotlight doesn't index (fault 2).
3. **Walk the sources in the agent to find marks.** A second walk of 1.6 million items before each backup: slower
   than the backup's own, and the opposite of the FSEvents work (A).

## Design

### restic: `0.20.0-restorey.2`

One patch file, `patches/restic-0.20.0-restorey.2.patch`, replacing `.1`: everything in `.1` plus the following.
`scripts/fetch-binaries.sh` and `scripts/verify-bundle.sh` move to the new version string. `Version` becomes
`0.20.0-restorey.2`, so snapshots made by this build can be told apart.

- **`RESTIC_BACKUP_SKIP_MARKED=1`** adds a reject function to `collectRejectFuncs` (`cmd/restic/cmd_backup.go`), for
  `backup` only and not with `--stdin`. It is implemented in `internal/archiver/exclude.go` next to
  `RejectCloudFiles`. restic calls it after the item's `lstat` and before opening it, and never on a backup target
  (`explicit` in `archiver.go`). So a source is never skipped, and a rejected folder is not descended into.
- **Marked** means `unix.Lgetxattr(path, "com.apple.metadata:com_apple_backup_excludeItem", buf)` (no symlink
  followed: `XATTR_NOFOLLOW`) succeeds into a 64-byte buffer on the stack, with room to spare (revised 27 Nov 2026,
  final review: no allocation per item), and its value is the string `com.apple.backupd`. Time Machine's value is 61
  bytes; one that fills the buffer, or doesn't fit (`ERANGE`), is not marked. The value can be either:
  - a binary property list whose top object is that ASCII string (what `tmutil addexclusion` and
    `CSBackupSetItemExcluded` write: `bplist00_\x10\x11com.apple.backupd…`), decoded through its trailer and offset
    table, not by substring;
  - or those exact bytes, unencoded.

  Any other value is not marked: for example `com.apple.MobileBackup`, which the simulator sets for iOS backups.
  Neither is an error (absent, permission, anything else). No warning is printed for either.
- **"Back up anyway"**: `RESTIC_BACKUP_MARKED_KEEP_FILE=<path>` names a file of absolute paths, each ending in a NUL
  byte (any path can be written, newlines included), read once. An entry that isn't absolute, or a last one with no
  NUL, is a malformed file and fails the backup (an entry that can't match would silently keep nothing). A marked
  item is still backed up when an entry is
  the item itself, is inside it, or holds it. Paths are compared as restic sees them (absolute, cleaned), as
  `collapse` compares them today.
- **What was skipped**: `RESTIC_BACKUP_MARKED_REPORT_FILE=<path>` names a file restic appends each skipped item's
  path to, NUL-terminated, under a mutex (the archiver runs in parallel). The items are top-most by construction,
  since nothing below a skipped folder is reached. The file is opened `O_WRONLY|O_APPEND`, and not created by restic.
  If it can't be written, the run gets one warning and the skip still happens. restic's scanner (the second walk, which
  only totals the backup up for progress, left out with `--no-scan`) gets its own reject function from the same keep
  entries: it skips the same items but never writes the report, so each item is reported once (revised 27 Nov 2026,
  final review: the scanner had shared the archiver's function and reported every item a second time).
- Go tests alongside the patch, in `internal/archiver/exclude_marked_test.go`, covering the value decoding and the
  "Back up anyway" rules. They are run by `fetch-binaries.sh` before it builds
  (`go test ./internal/archiver -run 'Marked|TimeMachine'`).

### Agent

- `ResticInvocation` sets `RESTIC_BACKUP_SKIP_MARKED=1` for a backup when `plan.skipsItemsMarkedNotForBackup` is
  on, along with the two file variables. It sets them the way it sets `RESTIC_BACKUP_EXCLUDE_XATTR`: a raw
  repository's environment can't override them. `--exclude-file` for marked items goes.
- Before restic starts, the runner writes the keep file (the plan's `backUpAnyway`, NUL-terminated) and creates an
  empty report file. Both live in the existing `not-for-backup` folder, 0600 in 0700. Both are removed when restic
  ends, however the step ends; the start-up removal of the folder after a crash is unchanged. If they can't be
  written, the backup runs without skipping marked items, logged at ERROR (the safe direction, as today).
- After restic exits, `markedNotForBackupSkipped` is the number of entries in the report: the same meaning as now,
  the top-most items skipped. The run log gets one line, "Skipped N items apps mark as not for backup", with the
  first 10 `~`-shortened paths. It's information, never a warning.
- **Removed from the agent**: the Spotlight look before each backup (`notForBackupList`, `stillMarked`,
  `MarkedItemsScan.offPool` there), `PlanRunHistory.lastMarkedItems`, the two deadlines in `RunnerDependencies`, and
  their log lines. An old `state.json` that still has `lastMarkedItems` decodes, and the key is dropped on the next
  write. `MarkedNotForBackup.collapse`, `MarkedItemsScan` and `SpotlightMarkedItems` stay for the app.

### What the person sees

Nothing new in the UI. Backups stop including marked items when Spotlight is slow, and the DuetExpertCenter
warnings stop. The sheet's list can now miss an item the backup does skip, one Spotlight hasn't indexed. The sheet's
existing note ("may be incomplete") already allows for that, and a "Back up anyway" entry on a folder above such an
item still covers it.

### Tests

- **Real restic, local repository** (`ResticInvocationAcceptanceTests`; no B2):
  - a temp tree with marked files and folders written with `setxattr` in both value forms;
  - a `com.apple.MobileBackup` item and an unmarked one;
  - the source folder itself marked;
  - "Back up anyway" entries on a marked item, inside a marked folder, and above a marked item.

  The test backs it up, `restic ls` the snapshot, and asserts exactly what is in it and what the report file lists.
  Switch off: everything is in it.
- **Runner tests**:
  - the files are written, passed and removed on success, failure and cancel;
  - the count comes from the report;
  - a write failure runs the backup unskipped and logs at ERROR;
  - no Spotlight look is made.
- **Snapshot comparison against the old way**: before the agent change lands, one local run over the same temp tree
  with the old `--exclude-file` list and one with the patch. Same snapshot contents apart from the items Spotlight
  can't see (none in a temp tree once indexed, or the comparison uses the injected list).

## Left to the builder

The Go test layout, the exact wording of the run-log line (Australian English), and how the acceptance test waits
for nothing: it writes the attribute itself, so Spotlight isn't involved.

## My calls (owner to check)

- Accepting the unencoded value as well as the property list. Spotlight's value match accepts both; whether Time
  Machine does is unverified.
- Removing the agent's Spotlight look entirely, rather than keeping it as a second source.
- One combined patch file at `restorey.2`.
- After installing, a live check on the next backup. The DuetExpertCenter files are refused to restic's `open`; the
  design assumes the agent can still read their attribute. If the agent's context refuses that too, those 2 files
  would still be reported, and we'd need a default exclusion for the folder instead.
