# Unusually large folder listings: a check after each backup — design

30 Nov 2026. Owner asked on 27 Nov 2026 to prevent the restic cache building up ("38 GB is too much"); thresholds
approved 30 Nov 2026 ("yep"). Owner first chose a restic patch for the figure ("option 1"), then, unsure about
carrying another patch, chose measuring what the cache gains instead (30 Nov 2026, "yes"). Design approved 30 Nov
2026 ("looks good").

## Why

From the plan's first backups until 25 Nov 2026 00:35Z, every backup of the home folder stored about 1.1 GB of new
folder listings (restic's trees), against 8–25 MB since. The cause was `com.apple.data-container-personality`
extended attributes (866 MB in `~/Library/Containers`) going into the listings each time, fixed by
`RESTIC_BACKUP_EXCLUDE_XATTR` (restorey.1). Nothing told anyone: the backups succeeded, History showed "folder
listings 1.1 GB" in a line nobody watches, and the listings accumulated, kept by retention, in B2 and in the restic
cache (`~/Library/Caches/<bundle id>/restic`, which holds every tree pack and has no size limit) until it reached 38 GB.

The next cause will be different (another attribute, an app writing a huge folder, a restic change), so the check
watches the effect, not this cause.

## Goals

- A backup whose folder listings are far larger than usual is flagged, and the person is told while it keeps
  happening, not once.
- A bloated plan is caught even when it has been bloated from its first backups (as this one was).
- The cache's size can be seen without opening Finder.

## Non-goals

- Removing the bloated snapshots or pruning automatically: that loses restore points and is the person's call.
- A cache size limit or a Clear button (Plan 3, P2-1).
- Saying *which* folders caused it (the existing "Show Biggest Additions…" already lists the biggest folders when
  restic's per-item lines are there).

## Anti-goals

- A check that goes quiet because the bloat became the norm (a median that includes the bloated backups).
- A warning on every backup of a new plan, or on a one-off legitimate change (a large folder moved) more than once.
- A flagged backup counted as a failure: it saved everything; it is information that needs attention.

## Approaches considered (owner chose 3)

1. **restic reports the size.** restic's summary already totals the listings' bytes (`ItemStats.TreeSizeInRepo`,
   `internal/archiver/archiver.go:43` in 0.20.0) but only adds it into `data_added_packed`; three lines in our patch
   would output it. Exact, but one more change to carry on every restic upgrade (not in restic's master, and no open
   issue asks for it, checked 30 Nov 2026). Set aside by the owner.
2. **Use Restorey's own sum** (`BiggestAdditions.listingsBytesAdded`, each folder's `metadata_size_in_repo` from the
   per-item lines). No restic change, but partial when lines are dropped and gone if item B removes them.
3. **Measure what the cache gains (chosen).** restic saves every pack of folder listings into its cache as it
   uploads it (`internal/backend/cache/backend.go:49–74` in 0.20.0: `autoCacheTypes` stores a pack file whose handle
   `IsMetadata`, which the tree packer sets, `packer_manager.go:252`). So the pack files that appear in the
   repository's cache folder during a backup are exactly the listings that backup stored. No restic change, no
   dependence on per-item lines, and it measures the thing that grew.

## Design

### The measurement

- **Which cache folder.** restic names a repository's cache folder after the repository's ID
  (`<cache dir>/<id>/data/<2 hex>/<pack id>`). The agent learns the ID with `restic cat config` (its JSON `id`; no
  lock) after a backup of the plan that opened the repository (a snapshot, or unchanged), in the same turn of the
  repository's queue as the maintenance and never once winding down, and keeps it in the plan's run state
  (`PlanRunHistory.repositoryID`); a plan's repository address never changes (a different repository is a new plan,
  `PlanEdit`). A repository replaced
  at the same address keeps the old ID, and its folder then gains nothing in a backup whose summary says it added
  folder listings (`tree_blobs` > 0): that backup's figure is nil (not 0, which would look normal), and the ID is
  forgotten and read again after that backup.
- **What is counted.** Before restic starts, the agent lists the file names under `<id>/data`; after restic exits,
  it lists them again and adds up the sizes of the files that are new. Files restic removed meanwhile (it drops
  cached packs that are no longer in the index) don't count either way. Measuring starts from the backup after the
  one that read the ID, so the plan's first backup has no figure. It is read after a backup, never before one, because
  `cat config` is a networked command, and one running before a backup would refuse another plan's pre-backup upload
  speed test. A folder that is empty or missing before the backup gives no figure (nil): the cache was cleared
  (macOS purging ~/Library/Caches, or the person clearing it), so restic downloads the parent snapshot's tree packs
  again during the backup, and counting them would flag an ordinary backup. The ID is kept, and the next backup is
  measured. An empty or missing folder is still listed after the backup: if it is still empty and the summary says the
  backup added folder listings, the ID is forgotten as for a replaced repository (the figure stays nil). Creating the
  repository (`restic init`) forgets any ID kept for the plan too.
- **A repository shared with a client that prunes.** When another restic client prunes the repository, restic drops
  the cached packs that prune rewrote and downloads the parent snapshot's folder listings again during the next
  backup, which can give that backup one false flag; it stays out of the baseline, so the usual figure is unaffected.
- **When.** Backups that made a snapshot only. The figure goes on the run record (`RunRecord.listingsStored: Int64?`);
  nil when it couldn't be measured (no ID, a listing failed), and on records written before this. The run log gets
  one line: "Folder listings stored: 18.4 MB".

### The rule

Each backup that made a snapshot and has the figure is measured, in the runner, against the plan's
**baseline**: the figures of up to the last 10 earlier backups that have one, are not the plan's first backup, and
were not flagged themselves.

A backup is flagged when its listings are **over 100 MB** and either:

- the baseline has at least 3 backups, and the listings are at least **5×** the baseline's median; or
- the baseline has fewer than 3, and the listings are **over 500 MB**.

The plan's first backup is never flagged and never in the baseline (every folder is new, so its listings are the
whole tree). Because flagged backups stay out of the baseline, a plan that keeps storing 1.1 GB is flagged every
time, until a backup comes in under the line. A one-off large change is flagged once.

The result is kept on the run record (`RunRecord.listingsGrowth`: this backup's bytes, the median or nil, like
`BackupShrink`), so History and the alert read it without recomputing.

### What the person sees

- **History**: the row is amber (`HistoryRow.Kind.warning`), the outcome stays "Backed up", and the note says
  "Folder listings 1.1 GB, about 60 times the usual 18 MB" (or "…, unusually large for this plan" with no median).
  The existing "Show Biggest Additions…" stays.
- **Menu and Overview** (final review, 30 Nov 2026): while the alert stands, the plan's line reads "Unusually large
  backups: see History" at warning severity, which also colours the Overview headline ("Needs attention", with that
  reason) and the menu bar icon, with notifications on or off.
- **Notification**: a new `AlertCondition.listingsGrowth`, raised while the plan's newest backup with the figure is
  flagged, cleared by the next one that isn't (backups without the figure neither raise nor clear it). It follows the
  existing repeat rule (`shouldNotify`: at once, then 1 h, 6 h, then every 24 h). Title "Unusually large backups —
  <plan>", body naming the size and the usual size, and that History shows the backup. Never a failure: no `/fail`
  ping, `lastSuccessAt` unaffected, retention unaffected.
- **Diagnostics** (Option-click menu, and Copy Diagnostics): a line "restic cache: 38 GB", the total size of the
  agent's restic cache folder. The agent measures it once when it starts (after recovery) and at the end of each
  backup's turn of the repository's queue, after the maintenance, however the turn ends; at most once an hour (it is
  a few thousand pack files), except after a turn in which a prune ran, which is what shrinks the cache. It is never
  measured while the status is built, and sent in the status; nil until measured.

## Tests

- Real restic, local repository (`ResticInvocationAcceptanceTests`; no B2), with `--cache-dir` in a temp folder:
  `cat config` gives the ID that names the cache folder; after a backup, the new pack files under `<id>/data` add up
  to within a few kilobytes (pack headers) of the per-folder `metadata_size_in_repo` sum Restorey adds up today; a
  second, unchanged backup stores close to nothing. This is the test that catches restic changing how it caches.
- Measurement: files removed during the run don't count; a missing folder counts as empty; a listing failure gives
  nil; a replaced repository (folder gains nothing, `tree_blobs` > 0) gives nil and forgets the ID.
- Rule table: first backup; fewer than 3 in the baseline at 400 MB (no) and 600 MB (yes); 99 MB at 50× (no);
  120 MB at 5× (yes) and at 4.9× (no); ten bloated backups in a row all flagged; one bloated then normal (flagged once);
  records without the figure skipped in the baseline.
- An old `state.json` and old run records (no figure, no ID) load.
- Alert raise and clear, the repeat timing, and that a flagged backup is not a failure (no `/fail`, `lastSuccessAt`
  moves).
- History row kind and note wording; Diagnostics line and its place in the copied text.

## Left to the builder

How the ID is fetched (its own restic step or folded into the backup step), byte units (follow `DisplayFormat.size` and `BiggestAdditionsText`'s thresholds), the exact Australian English
wording, the record's coding keys, and where the cache measurement lives in the agent.

## My calls (owner to check)

- The 500 MB line while a plan has fewer than 3 normal follow-up backups, so a plan bloated from the start is caught.
- Flagged backups left out of the baseline, so lasting bloat keeps being reported.
- The existing alert repeat timing (now, 1 h, 6 h, then daily) rather than once a day.
- History shows it amber like a warning; the outcome text stays "Backed up".
- The cache size is the whole restic cache folder (all repositories), not just the plan's.
- A figure that can't be trusted is nil, never 0, so a broken measurement can't pass as a normal backup.
