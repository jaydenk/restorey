# Restore Files: choose a backup by date

Design, 7 December 2026. Status: awaiting the owner's approval.

## Why

The Restore Files window gives three restic commands, and the last is `restic restore latest --host <label>`. On the
first release checklist run (`docs/build-records/2026-12-01-v0.1-release/checklist-0.1.0.md`, step 4) that command
restored a snapshot made by a different install: the development build had backed up to the same repository under the
same host label four minutes after the release app. `latest` means "whoever backed up last under this label", and a
person has no way to see that, or to choose an earlier backup, without reading restic's own listing and copying an ID
by hand.

The owner's answer (7 Dec 2026): show a list of backups by date and time, let the person pick one, and put that
snapshot's ID into the command for them. The list holds every snapshot under the plan's host label, including those
adopted from before Restorey, since an old snapshot is often the one wanted in a restore.

## Goals

- The window lists the repository's snapshots for the plan's host label, newest first, each by local date and time.
- Picking one changes the restore command to restore exactly that snapshot.
- Each row says whether this plan made it, so two installs or two plans sharing a label can be told apart.
- A second restore command restores one folder from the chosen snapshot. A whole home folder is 13 GB or more; the
  checklist run needed this and the window gave no hint.
- When the list can't be had, the window still gives working commands: today's, with `latest`.

## Non-goals

- The v0.2 restore window (browse files, restore to Downloads; product spec §5.2). This is still the commands sheet.
- Running the restore from Restorey. The person still pastes into Terminal.
- Choosing a different host label, or the restore's target folder (`~/Restored` stays).
- Any change to the recovery kit. It is a printed page for a Mac that may have no Restorey, so it can't hold a list;
  it keeps `latest --host <label>` and its own listing command. Its digest and confirmation are untouched.

## Anti-goals

- A command that restores a snapshot other than the one the row describes.
- A window that is useless offline, while a backup is running, or against an older background process.
- Anything from the repository reaching the pasted command unchecked.

## Approaches

1. **Ask the repository when the window opens (chosen).** `restic snapshots --json --host=<label>` through the
   background process. Complete and true: it includes adopted snapshots and ones made by another install, and it never
   offers one that tidying has removed. Costs a few seconds and needs the repository to be reachable.
2. **Use Restorey's run history.** Instant and offline, since each successful backup records its snapshot ID. But it
   knows only this install's backups, so it lacks the adopted ones the owner wants listed, and it still offers
   snapshots that `forget` has since removed.
3. **Keep `latest`, add the plan's tag (`--tag restorey:<id>`).** No list at all; fixes only the shared-label case,
   finds nothing in a repository adopted but not yet backed up to, and still gives no way to pick an earlier backup.

The owner chose 1, listing every snapshot under the host label.

## Design

### The background process

A new request, `listSnapshots(planID)`, answers with the plan's snapshots:

- It runs the existing `.snapshots(allHosts: false)` invocation (`snapshots --json --host=<label>`), which nothing
  builds today.
- It takes its turn in the repository's queue, as every other restic call does (`inRepositoryTurn`), so it waits
  behind a running backup. It writes no run record and no run log, like the earlier-snapshots preview.
- Refused while draining and for a plan that isn't runnable, with the sentences those refusals already have.
- The reply is a list of entries, newest first: the snapshot's full ID, its time (UTC), its folders (`paths`), and
  whether it carries this plan's tag (`restorey:<plan id>`).
- An entry whose ID isn't exactly 64 lower-case hexadecimal characters is left out and counted in the agent's log.
  The ID goes into a command a person pastes, so nothing else is let through.

`SnapshotListing` already parses `snapshots --json` for adoption (time, host, paths). It gains the ID and tags; there
stays one parser of that output.

### The window

Below the plan picker, a list headed "Backup to restore", newest first, about eight rows high and scrolling:

```
Backup to restore
  7 Dec 2026, 10:02    Home                      another install or plan
▸ 7 Dec 2026, 09:51    Home                      this plan
  6 Dec 2026, 22:14    Home                      this plan
  3 Nov 2026, 08:30    Home, Volumes/Photos      before this plan
```

- The time is local, with the year. The middle column is the snapshot's folders, by name.
- The last column: "this plan" when the snapshot has this plan's tag; "before this plan" when it has no Restorey tag
  and is no later than the plan's adoption; otherwise "another install or plan".
- Selected when the list arrives: the newest snapshot made by this plan, or the newest of all if this plan has made
  none.
- While the list is being fetched the window shows today's three commands at once, with a line saying the backups are
  being listed (and, if a backup is running, that the list follows it). The list replaces nothing until it arrives.
- If it doesn't arrive (the process can't be reached, refuses, or the repository can't be read) or is empty, a
  sentence says why and the commands stay as today's.

### The commands

With a snapshot chosen, the window's commands are:

1. Tell restic where the repository is (unchanged).
2. List this Mac's snapshots (unchanged).
3. "Restore the backup from 7 Dec 2026, 09:51 to Restored in your home folder":
   `restic restore <full id> --target ~/Restored`
4. "Or restore one folder from it":
   `restic restore <full id> --target ~/Restored --include '/full/path/of/the/folder'`, with a line under it saying
   to replace the path, and that the folder arrives under `~/Restored` at its full path.

`RestoreCommands.make` gains an optional chosen snapshot; without one it makes exactly today's three commands, which
is what the recovery kit keeps calling. Paste-safety rules apply to the new commands as to the others.

## Constraints

- Australian English in every sentence shown. Times stored and sent in UTC, shown in local time.
- An older background process doesn't know the request; the call fails and the window falls back, as above.
- The list request must not prompt for Touch ID: it reads no secret into the app.
- README ("Restore Files…" and "restore without Restorey"), the UI design note and `CHANGELOG.md` are updated with
  the code.

## Decisions made here, for the owner to check

- The full 64-character ID goes in the command, not restic's 8-character short form: it can't be ambiguous.
- The list waits its turn behind a running backup instead of running beside it. That can be minutes; the window is
  usable meanwhile with `latest`.
  **Reversed by the owner, 8 Dec 2026**, once the window restored from the app: a restore couldn't be chosen while a
  backup ran. The list now reads with `--no-lock`, outside the repository's queue (about five seconds against B2),
  and the window shows the list it last had at once while the fresh one is read.
- The recovery kit is left exactly as it is.
- The fourth command's path is a placeholder the person edits; the window has no folder picker.
- "Before this plan" needs only no Restorey tag and a time no later than the plan's adoption. It doesn't also need
  the snapshot's folders to match the plan's, as the earlier-snapshots tidy does: this label describes, it removes
  nothing.
- The folders column shows each folder by its last name, the home folder as "Home", and a path outside the home folder
  in full without its leading slash.

## Left to the builder

- The reply's type names and where the list state lives in `RestoreFilesModel`.
- The control used for the list (a `List` or `Table`), column widths, and the window's height with it.
- The call's time limit on the app's side.
- The exact wording of the waiting and failure sentences, in the style of the window's existing text.

## Tests

- The parser: IDs, tags, an invalid ID dropped, restic's nine-digit fractional seconds.
- The commands: with and without a chosen snapshot; the recovery kit's text unchanged.
- The request against a real restic fixture repository: this plan's, another plan's and an untagged snapshot each
  classed correctly; refused while draining.
- The model: fetching, arrived, failed and empty each show the right commands; changing plan drops the list.
