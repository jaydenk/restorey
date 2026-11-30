# Unusually large folder listings: a check after each backup — design

30 Nov 2026. Owner asked on 27 Nov 2026 to prevent the restic cache building up ("38 GB is too much"); thresholds
approved 30 Nov 2026 ("yep"); restic reporting the figure itself chosen 30 Nov 2026 ("option 1").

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

## Approaches considered (owner chose 1)

1. **restic reports the size (chosen).** restic's summary already totals the listings' bytes
   (`ItemStats.TreeSizeInRepo`, `internal/archiver/archiver.go:43` in 0.20.0) but only adds it into
   `data_added_packed`. Three lines in our patch output it. Exact on every backup, and independent of restic's
   per-item lines, which item B (their cost) may remove.
2. **Use Restorey's own sum** (`BiggestAdditions.listingsBytesAdded`, each folder's `metadata_size_in_repo` from the
   per-item lines). No restic change, but partial when lines are dropped and gone if B removes them.

## Design

### restic: `0.20.0-restorey.3`

`patches/restic-0.20.0-restorey.3.patch` replaces `.2`: everything in `.2`, plus a `metadata_added_packed` field in
the backup summary (`summaryOutput` in `internal/ui/backup/json.go`), set from `summary.ItemStats.TreeSizeInRepo`.
Nothing else changes; `data_added_packed` keeps its meaning. A Go test alongside the patch checks the field is
written with that value. `Version`, `fetch-binaries.sh` (including its `go test` filter), `verify-bundle.sh`,
`THIRD_PARTY_NOTICES`, `App/Credits.rtf` and the README move to `.3`.

### The rule

`BackupSummary` gains `metadataAddedPacked: Int64?`: nil when restic didn't give it (an older restic, a record written
before this). Each backup that made a snapshot and has the figure is measured, in the runner, against the plan's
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
- **Notification**: a new `AlertCondition.listingsGrowth`, raised while the plan's newest backup with the figure is
  flagged, cleared by the next one that isn't (backups without the figure neither raise nor clear it). It follows the
  existing repeat rule (`shouldNotify`: at once, then 1 h, 6 h, then every 24 h). Title "Unusually large backups —
  <plan>", body naming the size and the usual size, and that History shows the backup. Never a failure: no `/fail`
  ping, `lastSuccessAt` unaffected, retention unaffected.
- **Diagnostics** (Option-click menu, and Copy Diagnostics): a line "restic cache: 38 GB", the total size of the
  agent's restic cache folder. The agent measures it after a run ends, at most once an hour (it is a few thousand
  pack files), and sends it in its status; nil until measured.

## Tests

- Go (with the patch): the summary carries `metadata_added_packed` equal to `TreeSizeInRepo`.
- Real restic, local repository (`ResticInvocationAcceptanceTests`; no B2): the summary's field is present, and equals
  the sum of the per-folder `metadata_size_in_repo` Restorey adds up today (the two sources agree).
- Rule table: first backup; fewer than 3 in the baseline at 400 MB (no) and 600 MB (yes); 99 MB at 50× (no);
  120 MB at 5× (yes) and at 4.9× (no); ten bloated backups in a row all flagged; one bloated then normal (flagged once);
  records without the figure skipped in the baseline.
- `BackupSummary` decodes with and without the field; an old `state.json` loads.
- Alert raise and clear, the repeat timing, and that a flagged backup is not a failure (no `/fail`, `lastSuccessAt`
  moves).
- History row kind and note wording; Diagnostics line and its place in the copied text.

## Left to the builder

Byte units (follow `DisplayFormat.size` and `BiggestAdditionsText`'s thresholds), the exact Australian English
wording, the record's coding keys, and where the cache measurement lives in the agent.

## My calls (owner to check)

- The 500 MB line while a plan has fewer than 3 normal follow-up backups, so a plan bloated from the start is caught.
- Flagged backups left out of the baseline, so lasting bloat keeps being reported.
- The existing alert repeat timing (now, 1 h, 6 h, then daily) rather than once a day.
- History shows it amber like a warning; the outcome text stays "Backed up".
- The cache size is the whole restic cache folder (all repositories), not just the plan's.
