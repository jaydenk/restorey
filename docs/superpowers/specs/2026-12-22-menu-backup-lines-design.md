# The menu's lines while a backup runs: design

22 Dec 2026. **Status: approved by the owner on 22 Dec 2026**, with the four choices below as written. Roadmap: [0.3.0](../../roadmap-0.3.0.md), item 8.

## Why

During the 0.2.0 walkthrough the owner saw this under a running plan and could not read two of its three lines:

```
Backing up
63 of 268 GB · ~4 min
257 GB, 2 weeks ago
```

- "63 of 268 GB" is how much of everything in the plan restic has looked at, unchanged files included. A typical
  backup stores about 1 GB, so it reads as two hundred times the real work.
- "257 GB, 2 weeks ago" is the repository's size and when it was measured. Nothing says so. The line normally starts
  with the destination's name, which is left out when it reads the same as the plan's name.

## What it becomes

```
Backing up
Checked 63 of 268 GB · 1.2 GB new so far · ~4 min
Last backed up at 10:16
```

### Line 2

| Case | Text |
|---|---|
| Still counting | "Checking for changes… 412,000 files so far" (unchanged) |
| Normal | "Checked 63 of 268 GB · 1.2 GB new so far · ~4 min" |
| Nothing stored yet | "Checked 63 of 268 GB · nothing new so far · ~4 min" |
| The agent is older than the app | "Checked 63 of 268 GB · ~4 min" |
| Retrying | "Retrying after a problem" (unchanged) |

- "New so far" is the compressed, encrypted data this backup has added to the repository: files and folder listings.
  The agent already totals it for the "Biggest additions" log line (`BiggestAdditionsCollector`); it is not sent to
  the app today. No change to restic.
- A file counts when restic finishes it. A single very large file shows nothing new until it is done, while "Checked"
  keeps moving. Accepted; fixing it would need a restic patch.
- The same text appears in the Overview and on setup's Done step, which use the same line.

### Line 3

| Phase | Status line says | Line 3 |
|---|---|---|
| Idle, skipped, or a restore's note | "Backed up at 14:16" | The destination, or nothing when it reads the same as the plan's name |
| Running, paused, updating | nothing about the last backup | "Last backed up at 10:16" |
| Failed, stopped | nothing about the last good backup | "Last backed up yesterday at 09:05" |
| Any of the two rows above, never backed up | | "No backup yet" |

- "Last backed up" uses the app's existing meaning (`status.lastBackup`): a backup that saved a snapshot, including one
  that could not read a few files. Interrupted, cancelled and failed runs do not count.
- The wording follows the tooltip and the Schedule caption: "at 14:16", "yesterday at 09:05", "9 Nov at 09:05".
- While running, paused or failed, "Last backed up …" replaces the destination; it does not follow it.

### The repository's size

The menu is the only place it is shown. It moves to the plan's Overview as "Repository size: 257 GB, measured 2 weeks
ago". It is measured only after a successful prune and when a repository is adopted, which is why it can be weeks
old; measuring it more often is not part of this change.

## Choices made by Claude, for the owner to change

The owner approved the design with these on 22 Dec 2026:

1. The time left stays, at the end of line 2. The menu gets wider.
2. The repository's size moves to the Overview; it is not removed.
3. "Last backed up" replaces the destination while running, paused or failed.
4. A complete backup keeps the app's existing meaning.

## How

- `BackupStatus` gains `bytesAdded: Int64?`, decoded only if present, as `secondsElapsed` is. An older agent sends
  none and the app falls back to the fourth row of line 2's table; an older app ignores the field.
- The collector exposes its running total, and the agent stamps it on each status it pushes (at most every 0.5 s, as
  now).
- `MenuPresentation.runningDetail` and `destination` produce the new text; the Overview gains the size row.
- The README's description of the menu is updated.

## Tests

- Presentation tests for every row of both tables, and for the Overview's size row with and without a measurement.
- A status with no `bytesAdded` decodes and gives the fallback line; a status with it survives encoding and decoding.
- The collector's running total equals its final total at the end of a run, and never decreases.
- The tests that pin today's text are updated, not deleted (`MenuPresentationTests`, `FirstBackupProgressTests`).

## Not in this change

- Why the owner's repository size is two weeks old (a prune missed, held back or switched off).
- A backup flagged as much smaller than the last one still counts as the last backup.
