# Browse a backup's files

Design, 8 December 2026. Status: approved by the owner, 8 December 2026. Amended 8 December 2026 where the build
differs (notes marked "As built"), the text they amend left in place.

## Why

Restore Files restores from the app ([stage 1](2026-12-08-restore-in-app-design.md)), but you have to name what you
want by its path: typed, or picked on this Mac if it is still there. Something deleted last month can be restored
only by remembering where it was. Stage 2 of the restore window ([product design §5.2](2026-11-09-restorey-design.md)):
open a backup, browse its folders, tick what you want, restore it. Stage 3, the timeline across backups, comes after
and reuses what this builds. **(10 Dec 2026)** Stage 3 is dropped: see the note at the head of the product design's
§5.2.

## What was measured

On the owner's newest home-folder backup on B2 (8 Dec 2026, 1,403,172 entries: 257,217 folders, 1,145,954 files),
from a throwaway build (branch `spike-restore-listing`, not merged):

| Asked of restic | Time | Result |
|---|---|---|
| One folder's contents (`ls <id> <dir>`), four folders, twice each | 3.6 to 4.7 s each, no faster the second time | 25 to 247 entries |
| The whole backup (`ls <id>`), three runs | 46.6, 52.5 and 61.4 s; first line at about 4 s | 634 MB of JSON |
| What changed since the previous backup (`diff`) | 32.1 s | 1,269 changes |
| What changed in three days / two weeks (`diff`) | 44.4 s / 55.3 s | 61,659 / 662,685 changes |

The listing kept as restic prints it compresses about ten to one (zstd 58.7 MB, lzfse 60.4 MB, gzip 59.8 MB) and
decompresses in under half a second, but reading 634 MB of JSON back took 5.3 s in a quick Python test. Keeping only
what a browser shows (depth in the tree, kind, size, modified time, name) is 78 MB, 21.6 MB with lzfse (0.8 s to
compress), and all rows read back in 0.4 s in the same test. None of the read times are measured in Swift yet.

What follows from it:

- One folder at a time is too slow to browse with: four seconds a click, every click.
- The whole listing is affordable once per backup, and worth keeping: about 21 MB each.
- `restic diff` walks both trees whatever changed, so it is no cheap way to update a listing.
- restic walks the tree depth-first, so nothing useful is complete before the end.

## Goals

- Choose a backup and browse its folders in the window, in Finder-style columns, without waiting on restic for each
  click.
- Tick any number of folders and files, anywhere in the backup, and restore them in one go to a new folder in
  Downloads.
- Search the chosen backup by name.
- A backup's contents are read from restic once, then kept: browsing that backup again is instant.
- An advanced setting, off to begin with: keep every new backup ready to browse, by reading its contents as soon as
  the backup finishes (owner, 8 Dec 2026: "i personally wouldn't mind waiting, but it's certainly a better user
  experience").

## Non-goals

- The timeline, "deleted on <date>", and merging several plans (stage 3).
- Another Mac's backups, cold-storage thaw, choosing the destination, restoring in place.
- Previewing a file's contents, or opening one from the backup.
- Updating an index from the previous backup's by its changes. The measurements say `diff` won't do it; listing only
  the folders a backup changed might, and is left as a later speed-up that produces the same file.

## Anti-goals

- A browser that shows something other than what the backup holds: a stale or half-read index presented as whole.
- Indexing that slows or blocks backups, or that the person can't tell is happening.
- File names leaking: the index is the names of everything the person backed up.
- A restore of ticked items that brings back more, or less, than was ticked.

## Approaches

1. **One folder at a time.** Rejected by the measurements above.
2. **The whole listing once per backup, kept as a compact compressed file (chosen).** The product design's "local
   index", with its format now decided by measurement.
3. **Keep restic's JSON, compressed.** A third the code of 2, three times the disk, and about ten times slower to
   open. Rejected.
4. **A database (SQLite) of every backup's entries.** Suits stage 3's cross-backup questions, but an hourly backup of
   1.4 million entries is a great deal of mostly identical rows unless folders are shared between backups, which is
   stage 3's design problem. One file per backup can be loaded into such a store later; nothing here prevents it.

## Design

### The index file

One file per backup, written by the background process (it holds the secrets and Full Disk Access) and read by the
app directly, since both run as the same user and the app isn't sandboxed. Nothing this size goes over XPC.

- **Where:** `~/Library/Caches/<bundle id>/listings/<plan ID>/<snapshot ID>.listing`: a sibling of restic's cache
  folder (`…/restic`), not inside it. By plan, since the app and the process both know a plan's ID at once, and
  deleting a plan removes its folder. Mode 0600 in a 0700 folder. Disposable: deleting it costs only reading the
  backup again. The app works out the path from the plan and snapshot; it opens the file only after the process has
  said it is ready.
  *As built (8 Dec 2026):* the app neither works out the path nor opens the file; see "The index file is encrypted".
- **What:** a small header (format version, snapshot ID, entry count) and one record per entry in restic's order
  (depth-first, names sorted): depth, kind (folder, file, link, other), size, modified time (UTC), name. No full
  paths: a path is its ancestors' names. The whole is compressed with lzfse, which macOS provides.
  *As built (8 Dec 2026):* the entry count and an end mark come at the end of the stream, not in the header, since
  the count isn't known until restic ends; the inner format version is inside the compressed stream, so a later
  format that isn't lzfse reads as unreadable, and either way the file is discarded and read again. The encrypted
  file around it has its own clear header (below).
- **Whole or absent:** written to a temporary name and renamed into place only once restic has exited 0 and the
  header's count equals the records written. restic prints no total of its own, so its exit status is the proof the
  listing is complete. A cancelled or failed read leaves nothing. A file whose header, count or decompression doesn't check out
  is deleted and read again.
  *As built (8 Dec 2026, after the final review):* every line restic prints must be the snapshot line (first only), a
  blank line or a node that reads whole (`LsNode.read`, `IndexSink`); restic 0.20.0 prints nothing else (the
  `ls.ndjson` fixture is its output). Any other line fails the read and nothing is written: the tree is built from each
  entry's depth, so a node dropped would put everything after it at that depth under the wrong folder in a listing
  that still opened as whole.
- **Kept until:** its backup is no longer in the plan's list (tidied away), or the total passes a limit, least recently
  asked for first. The process owns all of this: each request for a backup's contents marks its file as just used
  (its modification date), and after reading an index or listing a plan's backups it removes files for backups no
  longer listed and trims to the limit. At about 21 MB each, 40 backups is under 1 GB.
  *As built (8 Dec 2026):* the limit is 2 GB for every plan's listings together. The prune after a list of backups
  never removes an unfinished (`.partial`) file, since a read may be writing it; the prune at the end of a read does.
- **The cache line and Clear** (Settings ▸ General): the size shown includes the listings, and Clear removes them
  too. Clear stops an index being read instead of refusing; it still refuses while a backup or restore runs, as now.
  *As built (10 Dec 2026, review fixes):* a read is stopped only once Clear is going ahead, inside its hold of every
  repository's queue (`clearInHold`): a Clear refused for a backup or restore leaves the read alone. From then until
  the clear ends, nothing that runs restic outside the queues starts (`waitForCacheClear`): a window's read asked for
  meanwhile waits and then reads, instead of making Clear refuse with the busy sentence meant for a backup. A list of
  backups already being fetched refuses Clear with its own sentence (`AgentError.cacheBusyListing`).

### The index file is encrypted (owner, 8 Dec 2026)

Added after the design was approved: the owner asked that the listings be encrypted. They hold the name, size and
date of everything backed up, including things since deleted, and restic's own cache and the repository are
encrypted where a plain file in Caches is not: any program running as the user could read it.

- **Key:** 256 random bits per plan, made by the background process the first time it writes one of the plan's
  listings, kept in the Keychain with the plan's other secrets (the data-protection keychain, Restorey's access
  group), and deleted with the plan. It is not in the recovery kit: a listing is disposable, and a lost key costs
  only reading the backup again. Nothing prints it: the helper that hands restic its password doesn't know it.
- **Cipher:** AES-256-GCM (CryptoKit), over the compressed stream, in chunks, so the file is still written as restic's
  listing streams in. Each chunk's nonce is the file's random prefix and the chunk's number; what is authenticated
  with each chunk includes the format version, the plan, the snapshot ID, the chunk's number and whether it is the
  last. So a file that is truncated, reordered, altered, or copied from another backup or plan fails to open, and is
  discarded and read again. The clear header holds only the format's magic and version, the snapshot ID and the
  nonce prefix.
  *As built (8 Dec 2026, the builder's ruling, accepted):* each file is sealed under a key of its own, derived with
  HKDF-SHA256 from the plan's key, with 32 random bytes chosen for the file as the salt and "Restorey backup listing"
  plus the plan's ID as the info. Why: with "Keep new backups ready to browse" one plan can write thousands of
  listings a year, and under a single key a 4-byte random nonce prefix gives about a 1% chance of reusing a key and
  nonce after some 9,000 files, which breaks GCM outright; a key per file removes that. The clear header is 104
  bytes: the outer magic `RLSE` (distinct from the inner stream's `RLST`, so a listing from before encryption plainly
  reads as unreadable), the format version (2), the snapshot ID, and the 32 random bytes, of which the first 4 are
  the nonce prefix; a chunk's nonce is those 4 bytes and its number (64-bit, big-endian). Chunks are 1 MiB of
  compressed bytes, each stored as ciphertext and its 16-byte tag. Each chunk authenticates the whole clear header,
  the plan's ID, the chunk's number and the last-chunk flag. The last chunk is sealed only when the listing is
  finished, so a file cut at a chunk boundary also fails. A file that fails authentication is its own error
  (`unauthentic`), discarded and read again like the others. The key is stored as `plan.<ID>.listing-key`, which
  the plan's delete removes with its other secrets; it can't be sent in a plan save or a credential check, and isn't
  a credential (not probed, never marks a plan incomplete, not in the recovery kit). The process's "already read"
  check decrypts and authenticates the file without decompressing it; the app's parse checks the end mark and count.
- **Only the background process opens a listing.** The app no longer reads the file: it asks the process, which
  decrypts it and replies with the compressed contents (about 21 MB for a home folder), and the app decompresses
  and builds its tree off the main thread as before. The key never enters the app, in keeping with every other
  secret. This replaces "nothing this size goes over XPC" above: one reply of that size per backup opened.
  *As built (8 Dec 2026):* one request, `loadIndex`, does both: it reads the backup's contents if they aren't kept
  yet (as the window's request below, so the window's cancel and close stop it), then opens the listing and replies
  with the raw compressed stream (no JSON). It replaces `indexSnapshot` over XPC; the process keeps the read itself
  for the setting.
- What it doesn't protect against: a program that can read Restorey's Keychain items (Restorey itself, or code
  running inside it), and the names held in the app's memory while the window browses them.
  *As built (9 Dec 2026):* and, since the most recent backup's tree is kept so reopening it is instant, that backup's
  names for as long as the app runs.

### Reading a backup's contents

A new request, `indexSnapshot(planID, snapshotID)`: `restic ls --json --no-lock <id>`, outside the repository's queue
like the list of backups, streamed straight into the compact file without holding the listing in memory.

- Progress goes to the app through the status: entries read so far, against the backup's own count of files and
  folders when restic's list of backups gives one (newer backups carry it; older ones show the count alone).
  *As built (8 Dec 2026):* a read the advanced setting starts carries no total either (the backup's own summary has
  no folder count, and the file count alone would be passed), so it shows the count alone. The total is rounded as
  "about" ("about 85,000", "about 1.4 million"); a count that passes it shows alone.
  *As built (9 Dec 2026):* with a total the line is a percentage over a determinate bar, the count its tooltip
  (see "The window").
- One index is read at a time across the whole process. A request from the window comes first: it stops a read the
  advanced setting started for another backup, and that one is read afterwards.
- It starts when a backup is chosen in the window (so the newest of this plan's, when the window opens) and stops if
  the window closes before it finishes. Closing the window never leaves restic running for the window's sake; a read
  the advanced setting started carries on.
- It runs at utility priority and is never recorded in History. A drain waits for it; a delete of the plan stops it.
  *As built (8 Dec 2026, after the final review):* the read's handle is its own (`indexRead`), not among the plan's
  measurements, as a restore's is its own: Pause Backups and Cancel Backup leave it alone (Cancel Backup with only a
  read under way has nothing to cancel), and the system stop (`interruptAll`) and a delete (`stopIndexing`) stop it.
  It is still registered with the state while restic runs, so a drain and a delete wait for it.
  *As built (10 Dec 2026, a review fix):* the list of backups (`restic snapshots --no-lock`, outside the queue) has
  its own registration too (`snapshotListHandles`), for the same reasons: Pause Backups and Cancel Backup leave it
  alone, and the system stop and a delete of the plan (`stopSnapshotLists`) stop it.
- **The advanced setting**, in Settings ▸ General: "Keep new backups ready to browse". On, the background process
  reads each backup's contents once the backup and its tidy-up have ended, about a minute for a home folder, after
  restic's lock is released, so the next backup is never held up. Only backups made while it is on: turning it on
  reads nothing older, and if a read was missed (stopped, or the Mac slept) the next backup's end reads the newest
  only. Off (the default), contents are read when you browse.
  *As built (8 Dec 2026):* the request is `loadIndex` (above), not `indexSnapshot(planID, snapshotID)`. A window
  request that finds the setting reading the same backup joins that read; closing the window then hands the read
  back to the setting instead of stopping it. A window closed while its request still waits for another read to end
  starts no read.

### The window

The lower half of Restore Files, under the list of backups, becomes the browser.

```
Backup to restore
▸ 8 Dec 2026 at 13:21    Home        this plan
  8 Dec 2026 at 12:21    Home        this plan

[ Search this backup            ]                              3 items ticked, 1.2 GB
┌───────────────────┬───────────────────┬───────────────────────────────────┐
│ ☐ Applications    │ ☐ Desktop         │ ☑ FabFilter                      ▸│
│ ◪ Users          ▸│ ◪ Documents      ▸│ ☐ Invoices                       ▸│
│ ☐ Volumes        ▸│ ☐ Downloads      ▸│ ☑ notes.txt        4 KB  2 Dec    │
└───────────────────┴───────────────────┴───────────────────────────────────┘
Goes into a new folder in Downloads. Nothing on this Mac is replaced.
[ Show restic Commands ]                                [ Restore to Downloads ]
```

- **Columns** as in Finder: choosing a folder shows its contents in the next column. Each row has a tick box, a name,
  and for a file its size and modified date. A folder's box is ticked, clear, or mixed when only some of what is
  inside is ticked. Ticking a folder ticks everything in it.
- **It opens at the home folder** when the backup holds it, with the columns above it there to go up.
- **Search** lists entries of the chosen backup whose name contains the text, ignoring case and accents, each with its
  folder; rows can be ticked there, and choosing one shows it in the columns.
- **While the contents are being read:** a progress line ("Reading this backup's contents… 640,000 of about 1.4
  million items") in place of the columns, and stage 1's path field under it, so a restore by path never waits.
- **When they can't be read** (the repository can't be reached, the process is winding down): the sentence for why,
  and the path field.
- **Choosing another backup** keeps the place in the tree and the ticks where the new backup has the same paths, and
  drops those it hasn't, saying how many. They are held while the new backup's contents are read and carried over
  when they arrive.
- **A name restic's command line can't safely carry** (one holding a control character such as a newline) has no
  tick box of its own and says why; it is restored by ticking the folder it is in.

*As built (8 Dec 2026):*

- A folder whose every tickable item is ticked reads as the folder ticked, and so also covers the names in it that
  can't be ticked; unticking one item of a ticked folder leaves those names out, since they can't be named.
- In the path field `/` is everything, so a restore of everything is possible while the contents can't be shown.
- Search shows at most 500 matches, then says to type more of the name.
- Return doesn't press Restore to Downloads while the browser shows (it would fire before the list saw the key); it
  still does with the path field. When the contents can't be read, Try Again reads them again.
- Each row's control characters show as Control Pictures (`␊`), so a row stays on one line.

*As built (8 Dec 2026, after the final review):*

- Whether an entry can be ticked by itself depends on its whole path, not its own name (`BackupTree.canTick`, worked
  out once as the tree is built): an entry inside a folder whose name restic's command line can't carry has no box
  either, and says a folder above it is the trouble and that ticking a folder above that one restores it. It can't be
  unticked by itself either, so the ticks never name a path restic can't carry, and the roll-up and the unticking
  above follow from that rule unchanged.
- A selection restic can't be given for a reason other than its size (more than 1,000 items or 200,000 bytes of
  patterns) says so in its own sentence (`RestoreSelection.checked` says why), never "too many separate items".
- Whether Restore can be pressed is worked out once each time the ticks or contents change, the number of items
  first, so ticks far over the limit cost nothing and a render never builds paths.
- A browser no backup has been asked about isn't "reading". The window asks for the contents again whenever the plan
  or the backup chosen changes (keyed on both): two plans on one repository can have the same backup chosen.

*As built (9 Dec 2026, after the owner's hand check of 8–9 Dec):*

- **The columns are AppKit's `NSBrowser`** (`App/RestoreColumnsView.swift`), item-based, wrapped for SwiftUI: the
  hand-built SwiftUI lists didn't look like macOS's, scrolled sideways past the end and ignored left and right. Its
  rows are cells (NSBrowser has no view-based rows), drawn by an `NSBrowserCell` subclass: a system three-state
  checkbox, the system's icon (`NSWorkspace.icon(for: UTType)`: a folder, or the type the name's extension says, never
  a file on disk), the name and a file's size and date. A click on the box ticks without choosing the row (the browser
  claims that click in `hitTest`); Space ticks the row chosen and Return goes into it as the right arrow does (a local
  key monitor while the browser has the keys; Space ticks even after typed letters, as Finder's Space is Quick Look).
  `RestoreBrowser` stays the one source of truth: the browser reads each shown folder's entries from it
  (`visibleChildren`), keeping items only for the folders on screen, and a tick redraws only the rows on the way down
  to the highest entry whose box changed and the rows inside it (`TickChange`, `redraws(after:)`), never the whole
  browser. The tooltip ("Hidden item", why there is no box) comes from one tooltip area whose owner looks up the row.
- **Hidden items**: a name beginning with "." is hidden (`BackupTree.isHidden`); hidden rows are dimmed, with the
  tooltip "Hidden item" and "hidden" in the VoiceOver label. "Show hidden items" (on by default, for the window's
  lifetime) leaves them, and everything inside a hidden folder (`isConcealed`), out of the columns and search; a folder
  open inside a hidden one closes back to the folder above it, and a note says ticking a folder still restores them.
  Ticks and totals are unchanged.
- **Progress**: with the backup's own count, "Reading this backup’s contents… 46%" over a determinate bar (rounded
  down, at most 99% until done), the count as the bar's tooltip and VoiceOver value; past the count, or without one,
  the count with an indeterminate bar, as before. While "Keep new backups ready to browse" is off, a line under it says
  where to turn it on, with Open Settings… (Settings at General).
- **Search** stops early when a newer one replaces it (`BackupTree.scan` asks `isCancelled` every 4,096 entries), a
  spinner shows by the field while one runs, and each search's time and the entries it scanned go to the app's log,
  never its text. The 250 ms pause in typing is unchanged.
- **Reopening**: the most recently built tree is kept in the app's memory for its lifetime beside the kept lists of
  backups (`RestoreBrowser.KeptContents`, keyed by plan and backup, one at most), replaced by the next backup's and
  dropped on a memory-pressure warning (`DispatchSource.makeMemoryPressureSource`); reopening that backup asks the
  agent nothing. The agent's reply, decompress and parse, and the tree build are each timed in the app's log.

*As built (9 Dec 2026, on the owner's instruction):*

- **The path field fallback is removed**, with its Choose… button and open panel and `/` for everything: the browser
  is the only way to say what to restore. This replaces the "While the contents are being read" and "When they can't
  be read" bullets above as far as the path field goes, the 8 Dec notes on `/` and on Return with the path field, and
  the decision that the path field stays as the fallback. `RestoreForm` is now only the window's words: why Restore
  can't be pressed for what is ticked, and the lines for a restore under way.
- While the contents are read, Restore to Downloads is off and a line by it says "You can restore once this backup’s
  contents have been read." (beside the progress line, not instead of it). When they can't be read, the sentence for
  why and Try Again stay, Restore stays off, and the line says "Until they can be read, the commands under “Show restic
  Commands” restore this backup from Terminal." (`RestoreBrowser.restoreNote`). Restore has no Return shortcut: it can
  be pressed only while the browser shows, and Return belongs to the browser there.
- Clear… in Settings ▸ General, once it has worked, also drops the tree kept in memory, so the next opening of that
  backup reads afresh; a Restore Files window already open keeps showing what it has.

*As built (9 Dec 2026, after the owner's hand check of build 860):*

- **A click on a tick box ticks it.** In build 860 it didn't: the browser looked for the box measured from the row's
  edge (`NSBrowser.frame(ofRow:inColumn:)`), but on macOS 27 each column is an inset-style table (a private
  `NSTableView` subclass) that draws the cell 16 pt in from that edge, so the box drawn was to the right of where the
  click was looked for, and a click on it chose the row instead. The box's place and the place a click ticks are now
  both worked out from the frame the cell is drawn in (`TickBoxLayout`; the browser asks the column's table for it,
  `frameOfCell(atColumn:row:)`). The reproduction and the evidence are in
  `docs/build-records/2026-12-08-restore-browse/ui-round-2-report.md`.
- **The restic commands are a sheet, not part of the window** (owner: they needn't be on the same page). The
  "Show restic Commands" disclosure under Restore to Downloads (the sketch above) is gone. The same commands open in a
  sheet titled "Restore from Terminal" (`App/RestoreCommandsSheet.swift`): the copy buttons and "Copied", the
  paste-problem sentences, Show Passwords and Keys and the Option peek (its `OptionKeyMonitor` now on the sheet's
  window, which is key while the sheet is open), and Done, with Return and Esc closing it. Closing the sheet puts the
  secrets back to dots and stops a reveal's wait in the model itself (`commandsShown` going false calls
  `SecretReveal.closed` and `KeyWaiter.resignedKey`), not only through the sheet window's resign-key notification. It opens two ways: "Show restic Commands…" on a backup's context menu
  (`contextMenu(forSelectionType:)`, which hands over the row right-clicked, chosen or not; the backup is chosen
  first, since the commands restore the backup chosen), with the same command as the row's VoiceOver action (the
  accessibility tree showed the rows offer VoiceOver no menu of their own); and a "Show restic Commands…" button beside
  the line by Restore when a backup's contents can't be read, which line now reads "Until they can be read, restic can
  restore this backup from Terminal." (`RestoreBrowser.restoreNote`, `restoreNoteOffersCommands`). After Touch ID or
  the password, the sheet, not only its window, is made key again (`OwnerAuthentication.confirm`), so a reveal waiting
  for the key window carries on. The app's main menu has no item for it: it holds only the standard app, Edit, Window
  and Help menus.

### Restoring what is ticked

Stage 1's restore, asked for several items instead of one.

- The request carries the ticked items' paths, reduced first: a ticked folder stands for everything in it, so nothing
  inside it is sent.
- restic is asked once: `restore <id>:<the folder all the items share> --include=/<item>…`, each pattern escaped as
  in stage 1, so the items arrive in the new folder laid out from that shared folder down. One item behaves exactly
  as stage 1.
- **Always on the command line, never a pattern file.** restic reads a pattern file differently (it expands `$NAME`
  and trims spaces at the end of a line, so `$HOME.txt` or a name ending in a space silently matches nothing), and
  the command line has neither problem. So a selection has a size limit: what fits comfortably in one command
  (builder's figure, of the order of a thousand items). Past it the window says so and suggests ticking the folder
  instead; unticking one item in a folder of thousands is how the limit is reached.
  *As built (8 Dec 2026):* 1,000 items and 200,000 bytes of patterns (`RestoreSelection.itemLimit`,
  `patternByteLimit`).
- **Every ticked item is checked afterwards.** An include that matches nothing is silent in restic (it exits 0), so
  once restic ends the process looks for each requested item at its place in the new folder. Any that isn't there is
  listed with the items restic itself failed, and the folder is marked incomplete. Only when every one is there does
  the restore end "Restored".
  *As built (8 Dec 2026):* the check runs only when restic exited 0 (after a failure restic's own errors are the
  report), and when nothing at all arrived and the only items listed are ones the backup didn't hold, the ending is
  stage 1's plain "Nothing at that path in this backup". A summary without a list in the request never falls back to
  restoring everything: restic is given no snapshot and refuses.
- **What History and the status keep** is a summary, not the list: the snapshot, the shared folder, how many items,
  and the first few names. The full list is in the request and the run's log. A stage 1 record of one path still
  reads as before.
  *As built (8 Dec 2026):* the first five names. A last restore stored by stage 1's development build (never
  released) under its old key is dropped when read, which the status's lossy decoding allows.
- The folder is named for the one item, or "Restored 3 items …" for several.
- Everything else is stage 1's: the new folder in Downloads, progress, Cancel Restore, the endings, History.

## Constraints

- Australian English in every sentence shown. Times stored in UTC, shown in local time.
- No secret enters the app. The index holds no secret, but it is private: 0600, in the user's Caches, never logged,
  never in a diagnostic report.
- The app reads the index off its main thread; a 1.4-million-entry backup must open without the window stalling.
- The index format carries a version: a build that doesn't know a file's version deletes it and reads again.
- Nothing may read the disk on the background process's actors (`StatusPathPurityTests`): index files are written
  and removed off them.
- README, the UI design note and `CHANGELOG.md` are updated with the code.

## Decisions made here, for the owner to check

- The contents are read when a backup is chosen in the window, and the reading stops if the window closes first. With
  the advanced setting off, a backup you never browse is never read.
- The advanced setting is one switch for every plan, in Settings ▸ General, off by default.
- The index is read outside the repository's queue with `--no-lock`, like the list: it can run beside a backup.
- The browser replaces "One folder or file / Everything". Everything is ticking the top. The path field stays only as
  the fallback while contents are being read or can't be.
- Several items arrive laid out from the folder they share, not each at the top of the new folder: two items both
  named `notes.txt` from different folders must not collide.
- Search is by name only, within one backup.
- Ticks survive choosing another backup where the paths exist there.
- Index files for backups that have been tidied away are deleted; the rest are kept up to a size limit.
- A selection is limited to what one restic command can carry; larger ones are refused with advice, not split across
  several runs.
- After a restore the process checks each ticked item arrived, since restic doesn't say when an include matched
  nothing.
- Clear in Settings stops an index being read and removes the listings.
- With the advanced setting on, only backups made from then on are read ahead; older ones are read when browsed.

## Left to the builder

- The record layout inside the file and the in-memory form, so long as they meet the open-time constraint; the
  listings' size limit; the selection's limit.
- The control for the columns (AppKit's browser or a SwiftUI one) and its keyboard handling and VoiceOver labels.
- Type names, the request's shape, and how indexing progress sits in the status.
- The exact sentences.

## Tests

- The index: written from restic's real output and read back equal (names with tabs, newlines, non-ASCII, 255
  bytes); a truncated or corrupt file is rejected and removed; an unknown version likewise; a cancelled read leaves
  no file.
- Against a real restic fixture repository: indexing a backup lists exactly what `restic ls` does; a second request
  for the same backup reads the file, not restic; indexing runs while the repository's queue is held; refused while
  draining; stopped by a delete of the plan; with the setting on, a backup is followed by its index, and the next
  backup isn't delayed by it.
- The tree: children of a folder, tick states (ticked, clear, mixed) after ticking and unticking at several depths,
  the reduced list of paths sent, ticks carried to another backup.
- Search: case and accent folding, results in a stable order, a name present in two folders.
- Restoring several items: two in one folder, two in different folders with the same name, a folder and a file
  inside another ticked folder (sent once), names needing escaping (`$HOME.txt`, a trailing space), a selection past
  the limit refused, and a ticked item the backup doesn't hold reported missing with the folder marked incomplete.
- A window request stops a setting-driven read and that read resumes afterwards; closing the window stops only the
  window's read; Clear stops a read and removes the listings.
- A 1.4-million-entry index opens and searches within set time limits, measured in Swift.
