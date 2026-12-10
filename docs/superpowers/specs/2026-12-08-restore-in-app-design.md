# Restore from the app

Design, 8 December 2026. Status: approved by the owner, 8 December 2026.

## Why

Restoring today means pasting restic commands into Terminal. The Restore Files window lists a plan's backups by date
([snapshot list design](2026-12-07-restore-files-snapshot-list-design.md)) but then hands over commands. The owner
(8 Dec 2026): "i don't want the user to have to use terminal to do the restore."

The product design's restore window ([§5.2](2026-11-09-restorey-design.md)) is the destination: a file browser, a
timeline, restore to Downloads. The owner agreed to reach it in three stages. This is stage 1: the restore itself
runs from the app, with no browsing. Stage 2 adds browsing one backup's files from a cached listing; stage 3 the
timeline. Stages 2 and 3 reuse everything here, since both end in the same restore.

## Goals

- Pick a backup from the list, say what to restore, press a button; the files arrive in a new folder in Downloads.
- "What to restore" is everything in the backup, or one folder or file named by its path. This covers the case the
  0.1.0 checklist hit: one folder (`Documents/FabFilter`) out of a 13 GB backup.
- Progress while it runs, Cancel, and a list of any items that couldn't be restored when it ends.
- The restore keeps running with the window or the app closed, as backups do, and the window shows it again when
  reopened.
- The restic commands stay available for people who want them.

## Non-goals

- Browsing a backup's files, search, the timeline, deleted items (stages 2 and 3).
- Restoring in place, or over existing files. Out of scope for v1 in the product design.
- Choosing the destination. It is always a new folder in Downloads.
- Another Mac's backups (a different host label), and cold-storage thaw.
- Any change to the recovery kit.

## Anti-goals

- A restore that overwrites or deletes anything already on the Mac.
- A restore that looks finished when it isn't: cancelled, interrupted or with failed items, and nothing says so.
- A restore that quietly stops backups for hours without the app saying why.
- Anything from the app or the repository reaching restic's command line unchecked.

## Approaches

1. **The background process runs `restic restore` (chosen).** It already holds Full Disk Access, the secrets and the
   repository's queue, and it outlives the window. The app sends a request and watches progress.
2. **The app runs restic itself.** It would need the secrets in the app's process and its own Full Disk Access
   handling, and the restore would die with the window. Rejected.
3. **Mount the backup (`restic mount`) and let Finder copy.** Needs macFUSE, a kernel extension the person must
   install. Rejected.

## Design

### What restic is asked to do

Checked against restic 0.20.0's help and the stable manual (restore, scripting).

- Everything: `restic restore <id> --target <new folder> --json`. The files arrive at their full paths under the
  folder (`…/Users/kerrj/Documents/…`), as restic lays them out.
- One folder or file at `/a/b/name`: `restic restore <id>:/a/b --target <new folder> --include /<name> --json`. The
  manual: with `snapshot:subfolder`, include patterns are relative to the subfolder and it becomes the root under the
  target. So the item arrives as `<new folder>/name`, not buried under its full path. `--include` takes a pattern,
  so `*`, `?`, `[` and `\` in the name are escaped.
- `<id>` is the full 64-character ID the list already validates. The path must be absolute, with no `.` or `..`
  parts and no trailing slash; `/` alone means everything.
- No `--delete`, `--overwrite` or `--verify`. The target is always new and empty, so overwrite never applies. restic
  checks each blob's hash as it downloads; `--verify` would read every restored file a second time.
- The plan's download limit doesn't exist; no `--limit-download` in this stage.

### The background process

Two new requests: `restore(planID, snapshotID, path?)` and `cancelRestore(planID)`.

- **A restore is its own run, beside the plan's backup run**, not in its place. Today a plan has one run and a second
  is refused; a restore is registered separately, so it can be asked for while the plan is backing up and waits its
  turn. Cancel Backup, Pause Backups and the interrupts behind them reach backups only; `cancelRestore` reaches the
  restore only, waiting or running.

- **The destination is the process's choice, not the app's.** It creates
  `~/Downloads/Restored <name> <date> at <time>` (the item's name, or the plan's name for everything; the backup's
  local date and time, the time written `09.21` because `:` can't be in a Finder name; `/` and `:` in a name become
  `-`), adding ` 2`, ` 3` … if that exists. The request carries no destination.
- **It takes its turn in the repository's queue** like every restic call, so it waits behind a running backup, and
  backups of that repository wait behind it. A scheduled backup that comes due during a restore runs when the
  restore ends.
- **It is a recorded run**: a History entry (`Restored <what> from the backup of <date>`), a run log, and an
  in-progress marker, so a restore the process didn't survive is reported as interrupted on the next start. The
  marker and the record hold the destination, and the record the items that failed, so recovery can mark the folder
  and the window can show the ending later.
  *As built (10 Dec 2026, a review fix):* recovery also posts the restore-ended notification for it, once, in the
  window's words ("The restore was interrupted", and where what had arrived is, in the folder now marked
  `(incomplete)`). Its record is settled first, so a later start finds nothing to tell again.
- **Progress** comes from restic's `status` lines (`percent_done`, `files_restored`, `total_files`,
  `bytes_restored`, `total_bytes`) and reaches the app through the status it already pushes: the plan is "restoring",
  with those numbers. restic prints several `error` lines for one item and names it relative to the subfolder; they
  are kept as distinct items, by full path, each with its first message, up to a limit, with the count beyond it.
  restic's counts include folders, so the app says "items", not "files".
- **How it ends**, from the exit code and the `summary`:
  - 0, items restored: done. An empty folder restored is done too.
  - Nothing there: exit 0 with nothing restored (the last part of the path isn't in the backup), or exit 1 whose
    `exit_error` says the path is `not found` or `not a directory` (an earlier part isn't). Any folder made is
    removed. Matching restic's wording is brittle, so the fixture tests pin both messages; an unmatched exit 1 is an
    ordinary failure showing restic's message.
  - Items failed (error lines were kept): restic leaves a failed file in place, possibly with wrong content. The
    folder is renamed to end `(incomplete)` and the items are listed. They aren't deleted: an error can be about a
    file's attributes with its content good.
    *As built (10 Dec 2026, a review fix):* only when restic went on to the end: exit 0, or exit 1 with its own count,
    `Fatal: There were N errors` (restic 0.20.0's `cmd_restore.go`). Any other non-zero ending after item errors (a
    fatal error part-way, a signal) is a failed restore: "Restore failed" with restic's sentence, what arrived kept in
    the `(incomplete)` folder, and the items already reported still listed (`RestoreEnding.failed`'s `failedItems`).
  - Cancelled (SIGINT, exit 130) or interrupted (the Mac shut down, the process was killed): `(incomplete)` too.
  - Wrong password, repository missing, locked, credentials unavailable: the sentences those outcomes already have.
- **It keeps the Mac awake** while it runs, as a backup does.
- **Pause Backups doesn't touch it.** A restore is something the person asked for now. Cancel in the window, or the
  plan's Cancel in the menu, stops it.
- **An update waits for it**, as it waits for a backup: the wind-down before a restart interrupts nothing.
- **The conditions that skip a backup don't apply**: Low Data Mode, a phone hotspot, a skipped Wi-Fi network. The
  person asked for this now.
- **It never stops the plan, and a stopped plan can restore.** A backup that meets a wrong password stops the plan's
  schedule; a restore that does only reports it. A plan stopped for any reason can still be restored from, since
  that is when a restore is most wanted.
- **It raises no backup alert.** A failed restore isn't a failed backup: no "backup failed" condition, no failure
  ping. When a restore ends and the window isn't open, a macOS notification says how it ended.
- Refused while draining, for a plan that isn't runnable, and while that plan is already restoring.

### The window

The Restore Files window, which now opens without Touch ID: nothing secret is shown until asked for.

```
Restore Files                                         Plan: [ Home ▾ ]

Backup to restore
  8 Dec 2026 at 09:21    Home        this plan
▸ 7 Dec 2026 at 09:51    Home        this plan
  3 Nov 2026 at 08:30    Home        before this plan

What to restore
  ( ) Everything in this backup
  (•) One folder or file    [ /Users/kerrj/Documents/FabFilter      ] [ Choose… ]

Goes into a new folder in Downloads. Nothing on this Mac is replaced.

[ Show restic Commands… ]                             [ Restore to Downloads ]
```

- **Choose…** opens the ordinary open panel on this Mac's files; picking an item fills in its path. The field can be
  typed in too, for something since deleted. A path the backup's folders don't cover is said so before Restore is
  enabled (the backup's folders are already in the list's reply). The path goes to restic as given: restic matches
  it exactly, capitals included, and the "nothing at that path" sentence says to check them.
- **While it runs** the lower half becomes a progress bar, `1,204 of 4,646 files, 9.8 of 22 MB`, and Cancel. Waiting
  behind a backup says that. Closing the window leaves it running; the menu bar shows the plan as restoring.
- **When it ends**: `Restored 4,646 files to Downloads` with Show in Finder; or the same with
  `12 items couldn't be restored` and the list; or `Nothing at that path in this backup`; or the cancelled and
  failure sentences. The form returns for another restore. The ending stays in the window, across closing it and
  relaunching, until another restore of that plan starts.
- **Show restic Commands…** asks for Touch ID as the window did before, then shows the commands for the chosen
  backup, unchanged.
- When the list of backups can't be had, Restore is disabled with the reason; the commands button still works.
- An older background process doesn't know the request; the window says to restart Restorey.

## Constraints

- Australian English in every sentence shown. Times stored and sent in UTC, shown in local time.
- No secret enters the app's process for a restore, and nothing prompts for Touch ID except the commands button.
- The restore's record type must decode in later builds and be dropped, not crash, in earlier ones (the rule
  `ResticOperation` already follows). The released 0.1.0 app fails the whole status on a plan phase it doesn't know,
  so restoring is carried as a new optional field beside the phase, never as a new phase.
- README (Restore Files, and what a restore does and doesn't touch), the UI design note and `CHANGELOG.md` are
  updated with the code.

## Decisions made here, for the owner to check

- A restore holds the repository's queue, so that plan's backups (and any plan sharing the repository) wait until it
  ends. restic could run both at once; Restorey's one-at-a-time rule is kept because every other part assumes it.
- No Touch ID to restore. The files go to your own Downloads, and any program running as you can already read the
  originals.
- A cancelled or interrupted restore, or one where items failed, keeps what arrived in a folder marked
  `(incomplete)`, instead of deleting it or the failed files.
- A restore can be asked for while the plan is backing up, and waits. Cancel Backup doesn't cancel it, and its own
  Cancel doesn't cancel the backup.
- An update waits for a running restore to end, however long, as it does for a backup.
- A restore ignores the network rules that skip backups, and works on a stopped plan.
- A single item arrives directly in the new folder; "everything" arrives at its full path under it.
- Opening the window no longer asks for Touch ID; only the commands do.
- No free-space check before starting: the size isn't known until restic begins. If the disk fills, the items that
  failed are listed.

## Left to the builder

- Type names; how the restoring state and its numbers sit in the plan's status; the limit on kept errors.
- The exact sentences, in the style of the window's and the History's existing text.
- How the menu bar's line for a restoring plan reads, and the notification's text.
- The pattern escaping for `--include`, proved against real restic with names holding `*`, `?`, `[`, `\`, spaces and
  non-ASCII.

## Tests

- The invocation: everything; a folder; a file; names needing escaping; refused paths (relative, `..`, empty).
- Against a real restic fixture repository: a folder arrives directly under the target and compares equal to its
  source; everything arrives at full paths; a path not in the backup ends "nothing there" and leaves no folder; a
  cancelled restore leaves a folder marked incomplete; an existing destination name gets ` 2`.
- The queue: a restore asked for during the plan's backup waits behind it; a backup due during a restore runs after
  it; a second restore of the same plan is refused; refused while draining. Cancel Backup and Pause Backups leave a
  restore alone; `cancelRestore` leaves a backup alone and removes a waiting restore.
- A missing parent folder and a path through a file both end "nothing there"; a removed pack ends with the failed
  items listed once each, by full path, and the folder marked incomplete.
- A restore on a stopped plan runs; one that meets a wrong password doesn't stop the plan.
- A status carrying a restore decodes in a build that doesn't know the field.
- Recovery: an in-progress marker left by a killed process becomes an interrupted record.
- No backup alert or failure ping from a failed restore.
- The window's model: each ending shows its sentence; a path outside the backup's folders disables Restore;
  reopening during a restore shows its progress.
