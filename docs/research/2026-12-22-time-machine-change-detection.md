# How Time Machine finds what changed: research (22 Dec 2026)

Follows [2026-11-25-fsevents-change-detection.md](2026-11-25-fsevents-change-detection.md), for item 2 of
[the 0.3.0 plan](../roadmap-0.3.0.md). Research only: nothing here is a design decision.

## Summary

- **Time Machine does what we plan to do.** For a second or later backup it normally replays the volume's FSEvents
  history from a stored event ID, through the same public API we can call. APFS snapshots give it a frozen source to
  read from. Snapshot comparison exists in it, but is not its usual way of finding changes.
- **Its test for trusting the history is four checks**: the stored event ID isn't 0; the event store has a UUID; the
  UUID matches the stored one; the system's current event ID isn't lower than the stored one. Any failure means
  another method, in the end a deep scan. A time-out or error during the replay also makes it try another method.
- **It doesn't trust the history for ever.** It runs a full "consistency scan" periodically: every 90 days by default
  in macOS 27.2.1. Our 14 days is much stricter.
- **It does use Spotlight to find items marked "not for backup"**, by default, and also reads the attribute itself.
  Restorey's backups stopped depending on Spotlight in 0.2.0; only the app's Folders tab and sheet still ask it.
- **restic PR #4469 is not safe to copy as it stands.** A folder that is itself listed as changed, with nothing listed
  below it, is reused whole. That is what a "rescan this folder" event or a folder rename looks like.
- **There is no public snapshot-comparison API**, and creating snapshots directly needs an entitlement Apple grants on
  request.

## How claims are marked

- **[Documented]**: an Apple primary source (documentation, man page, SDK header).
- **[Observed: name]**: reported by a named secondary source from logs or behaviour.
- **[Observed: binary]**: read here from Apple's shipped programs on macOS 27.2.1 (26B131) with `strings`, `nm`,
  `codesign` and `otool`. Nothing was run. Apple doesn't document any of it and can change it in any update. A
  message in a program shows the case exists, not how often it happens.
- **[Observed: source]**: read in a third-party project's source code.
- **[Inferred]**: reasoning, with what it rests on.

Programs read: `/System/Library/CoreServices/TimeMachine/backupd`, and `fseventsd` inside `FSEvents.framework`.
The user's Time Machine logs, settings and backups were not read.

## 1. Finding changes without walking the disk

### HFS+ destinations (10.5 onwards)

- Apple says the File System Events API "provides the foundation for Apple's backup technology". [Documented:
  [Technology Overview][guide-tech]]
- backupd read each volume's FSEvents records to list changes, copied the changed items, and made hard links (to whole
  folders too) for the rest. With no usable record it did a "deep traversal", often over an hour. [Observed:
  [Oakley 2018][ecl-2018]]
- **The link to our design:** a hard link to an unchanged folder is the same idea as restic reusing the parent's
  subtree. [Inferred]

### APFS

| Period | Method | Source |
|---|---|---|
| High Sierra, Mojave (10.13–10.14) | Makes a new "stable" snapshot, mounts it with the last backup's "reference" snapshot, and appears to compare the two | [Observed: [Oakley 2018][ecl-2018]; he calls it his reading of the logs] |
| Big Sur (11) onwards | Still makes and mounts both snapshots, but normally chooses FSEvents; snapshot comparison "seems to have fallen out of favour" | [Observed: [Oakley 2021][ecl-2021]] |
| Ventura to Sequoia (13–15) | "Snapshot deltas were first choice in the past, but TMA has returned to preferring FSEvents when possible" | [Observed: [Oakley 2023][ecl-2023], [2024][ecl-2024]] |
| macOS 27.2.1 | Both are present: "Using FSEvents for source", "Using APFS snapshot diffing for source", "Deep scan required for source" | [Observed: binary] |

- **Snapshot comparison wasn't faster in the one comparison found:** 239 files identified in about 1.6 s by FSEvents,
  and 1,447 files in about 23 s by snapshots. They were different Macs. [Observed: [Oakley 2018][ecl-2018]]
- **What the snapshot gives it is consistency.** Files are copied from the mounted stable snapshot, not the live disk.
  [Observed: [Oakley 2021][ecl-2021]] backupd logs the event ID on both sides of making it: "EventID before stable:
  %llu after stable: %llu". [Observed: binary]
- **A second pass:** the replay marks some folders as "needing deep traversal", and only those are then scanned.
  [Observed: binary, "Doing secondary scan of nodes needing deep traversal"]

## 2. How it uses FSEvents

- **Calls.** backupd imports `FSEventStreamCreateRelativeToDevice`, `FSEventsCopyUUIDForDevice` and
  `FSEventsGetCurrentEventId`, all public. It doesn't import `FSEventsGetLastEventIdForDeviceBeforeTime`, so it goes
  by stored IDs, not by time. [Observed: binary]
- **Stream options.** It asks for file-level events (`0x10`), extended data, which adds the file ID (`0x40`), and CF
  types (`0x1`), with a 3-second latency. It doesn't set `kFSEventStreamCreateFlagFullHistory` (`0x80`).
  [Observed: binary, from disassembly]
- **What it stores.** An "event marker": date, last event ID, event-store UUID, snapshot transaction ID.
  [Observed: binary; the same fields are in a log line quoted by [Oakley 2021][ecl-2021]]
- **Two UUIDs.** Its log names a volume by both `fsUUID` and `eventDBUUID`. The second is what
  `FSEventsCopyUUIDForDevice` returns. [Observed: [Oakley 2018][ecl-2018]; binary]

What the public API promises:

| Item | Meaning | Source |
|---|---|---|
| Event IDs | Only ever increase, across restarts and drives coming and going; not tied to a clock | [Documented: FSEvents.h] |
| Store UUID | A different UUID means a different history (purged, disk erased, IDs wrapped). NULL means no history | [Documented: FSEvents.h] |
| Same UUID, lower event ID | May mean the volume was restored from a backup, or IDs wrapped or were purged. Stored events are invalid | [Documented: [guide][guide-using]] |
| `MustScanSubDirs` | Rescan that folder and everything below it | [Documented: FSEvents.h] |
| `UserDropped`, `KernelDropped` | Always come with `MustScanSubDirs`; do a full scan of everything watched | [Documented: [guide][guide-using]] |
| `EventIdsWrapped` | Stored IDs are no longer valid | [Documented: FSEvents.h] |
| `HistoryDone` | End of the replay. Without it, the replay isn't known to be complete | [Documented: FSEvents.h]; second sentence [Inferred] |
| `FullHistory` (10.15+) | "it is possible that some events may get skipped due to the way they are stored"; the flag returns the whole stored chunk holding `sinceWhen`, so some events are older than asked for | [Documented: FSEvents.h] |
| `kFSEventStreamCreateDeviceState` (macOS 26+) | "Return fsevents archive info for device". No other documentation found | [Documented: FSEvents.h] |

- **Trap in Apple's documents.** For `FSEventsGetLastEventIdForDeviceBeforeTime`, the header says the time is seconds
  since 1970 and the [guide][guide-using] says since 2001. Both are Apple's. We don't need the call: store the ID.
- **The header's own caution:** the stream "should NOT be treated as a form of historical log that could somehow be
  replayed to arrive at the current state". It says which paths to look at, not what happened. [Documented: FSEvents.h]

## 3. When it does a full scan

### The checks before using the history

In backupd's `isFSEventRecordUsable(for:marker:)`, in this order [Observed: binary, from disassembly]:

| Check that fails | Message |
|---|---|
| No stored event ID | "Cannot use FSEvents: Event ID was 0." |
| The store has no UUID | "Cannot use FSEvents: Event store UUID was nil." |
| UUID differs from the stored one | "Event store UUIDs don't match for volume: …" |
| Current event ID is lower than the stored one | "Current fsevent < last backup event (…" |

### Other cases

| Case | What it does or logs | Source |
|---|---|---|
| First backup | "First backup of source: …" | [Observed: binary] |
| No usable method | "Deep scan required for source: …"; "Using a deep scan for want of a better EventCollectionStrategy" | [Observed: binary] |
| Replay stalls | "Event collection timing out because no FSEvent callbacks received in more than …" | [Observed: binary] |
| Replay fails | "Failed event collection with error: …). Retrying collection with a different strategy..." | [Observed: binary] |
| Periodic check | "periodic consistency scan for …". Default 7,776,000 s, which is 90 days; the `ConsistencyScanInterval` setting is in days and 0 turns it off | [Observed: binary, from disassembly] |
| Version change | "snapshot version change consistency scan for …". Which version isn't stated | [Observed: binary] |
| Disk inherited from another Mac | "first backup after disk inheritance for … - consistency scan required" | [Observed: binary] |
| Interrupted backup | "Catching up on events since first interruption", by FSEvents, snapshot comparison or deep scan | [Observed: binary] |
| Events dropped or merged | Reasons recorded per folder: "must scan subdirs", "kernel dropped event", "user dropped event" | [Observed: binary] |
| Exclusions changed | "Injecting event for exclusion changed since last backup: …" | [Observed: binary] |

An older log shows a periodic scan in full: "Forcing deep traversal on source", "reason:must scan subdirs|require
scan|", "periodic consistency scan for '/'". It took 48 minutes. [Observed: [Oakley 2018][ecl-2018]]

**A new destination** should be a first backup for that destination, so a full copy. The marker belongs with the
backup: volume-store attributes for the last event ID and event-store UUID are named in backupd. [Inferred from those
names, and from the first-backup case]

### Gaps: most of the detection is in fseventsd

No check in backupd was found for an unclean shutdown. It relies on fseventsd giving the volume a new UUID when it
throws the history away. [Inferred from the four checks above]

fseventsd's reasons to discard or stop recording history [Observed: binary]:

- "event logs in %s with volume UUID [%s] … out of sync with volume. destroying old logs."
- "Failed to load UUID. Removing all old log files in %s"
- "event id's wrapped for volume %s"
- "%s: LOW DISK SPACE - logging disabled"
- "Logging disabled (no_log) completely for device"
- It also prunes old history. The rule wasn't worked out.

**The out-of-sync test allows about two minutes.** It compares the volume's last-modified time with the time on
fseventsd's own `fseventsd-uuid` file. If the volume is less than 120 seconds newer, the history can be kept.
[Observed: binary, from disassembly] **So a crash or power cut might lose the last events and keep the same UUID, and
neither Time Machine's four checks nor ours would notice.** [Inferred; not tested, see experiment 1]

An Apple engineer on the filesystem-dev list gives two causes of a changed UUID: fseventsd crashing (rare), and the
volume being changed by a system without fseventsd, where "we don't know what changed and thus have to toss the
history". Seen only as a search extract of [the 2015 thread][list-2015]; the page couldn't be opened, so the wording
and author are unchecked.

## 4. Exclusions

### The kinds

| Kind | How it is set | How it is stored | Source |
|---|---|---|---|
| Sticky | `tmutil addexclusion`; `CSBackupSetItemExcluded(…, excludeByPath: false)` | Attribute `com.apple.metadata:com_apple_backup_excludeItem` on the item. Follows moves and copies | [Documented: `man tmutil`, BackupCore.h]; the attribute [Observed: [Oakley 2025][ecl-excl], binary] |
| Fixed path | `tmutil addexclusion -p` (root and Full Disk Access); `excludeByPath: true` | A path list. Applies to whatever is at that path | [Documented: `man tmutil`, BackupCore.h] |
| Volume | `tmutil addexclusion -v` (root and Full Disk Access) | By file-system UUID | [Documented: `man tmutil`] |
| Standard list | Apple | Once `StdExclusions.plist`; that file isn't on this Mac. Each backup's `.exclusions.plist` has the list | [Observed: [Oakley 2025][ecl-excl]]; the missing file checked here |

- `URLResourceKey.isExcludedFromBackupKey` is public. Apple says to set it at every save, because common file
  operations reset it, and elsewhere that it is guidance and "not a mechanism to guarantee those items never appear in
  a backup". [Documented: [key][doc-key], [article][doc-icloud]] Oakley puts these items in a list of their own,
  `apiExclusionPaths`. [Observed: [Oakley 2025][ecl-excl]] Whether setting the key writes the same attribute wasn't
  checked (experiment 6).
- `CSBackupIsItemExcluded` is public and says whether an item **or any folder above it** is excluded.
  [Documented: BackupCore.h] It answers for one path at a time and can't list items.

### Does Time Machine rely on Spotlight?

**Yes, by default, but not only on Spotlight.** [Observed: binary]

- It has the message "Non-standard configuration disables using Spotlight to find sticky exlcusions!" [sic]. The
  setting behind it (`TMDisableSpotlightStickyExclusions`) defaults to off, so the standard configuration uses
  Spotlight.
- It passes `findStickyExclusionsUsingSpotlight:` when it sets up its rules for a backup.
- It also calls `getxattr` for the attribute, and logs "Injecting changed-exclusion event for sticky-excluded path"
  from the code that filters events.

The likely shape is a Spotlight list at the start, plus a direct check on items the event replay brings up.
[Inferred] What it does when Spotlight is slow or hasn't indexed an item is unknown.

**This corrects our 27 Nov design note** ([marked items in restic](../superpowers/specs/2026-11-27-marked-items-in-restic-design.md)),
which says Time Machine "reads the attribute on each item as it walks". That is at most half of it. The decision taken
there still stands: checking in the walk is more reliable than either half.

### Where Restorey is now

The brief for this research said Restorey asks Spotlight before each backup. **It no longer does.** Commit `84db659`
(27 Nov 2026) removed that, and it is in v0.2.0: restic reads the attribute on each item as it walks. Two callers of
Spotlight remain, `PlanFoldersTab.swift` and `NotForBackupSheet.swift`, both only to show the list. So:

- Item 3 of the 0.3.0 plan, as written, describes behaviour from before 0.2.0. If time-outs are still seen, they are in
  the app's list, or the installed build is older. Check which before working on it.
- The app could show the list restic already reports from the last backup, and not ask Spotlight at all. [Inferred]

## 5. What a third-party app can use

For a notarised, non-sandboxed Developer ID app:

| Mechanism | Status | Source |
|---|---|---|
| `FSEventStreamCreate`, `…CreateRelativeToDevice` with a stored `sinceWhen` | **Public** | [Documented: FSEvents.h, [guide][guide-using]] |
| `FSEventsCopyUUIDForDevice`, `FSEventsGetCurrentEventId`, `FSEventsGetLastEventIdForDeviceBeforeTime` | **Public** | [Documented: FSEvents.h] |
| `FSEventsPurgeEventsForDeviceUpToEventId` | Public, root only. Never call it: it destroys other apps' history | [Documented: FSEvents.h, [guide][guide-using]] |
| Reading `/.fseventsd` directly | Root only; Apple says never to | [Documented: [guide][guide-sec]] |
| All events, whoever made them | Only guaranteed to root. Others get events for folders they can reach | [Documented: [guide][guide-sec]] |
| Events inside privacy-protected folders | Needs Full Disk Access | [Observed: [Arq][arq-perm]]; no Apple source found |
| `fs_snapshot_create`, `_list`, `_delete`, `_rename`, `_mount`, `_revert` | **Entitlement-only**, and root | [Documented: `man fs_snapshot_create`] |
| `com.apple.developer.vfs.snapshot` | Granted by Apple on request, and must be in the provisioning profile | [Observed: search extracts of Apple staff replies, [89635][f-89635] and [786595][f-786595]; the pages couldn't be opened] |
| `com.apple.private.vfs.snapshot` | **Private.** backupd has it | [Observed: binary] |
| `tmutil localsnapshot` | Public command. Snapshots every APFS volume in the Time Machine backup | [Documented: `man tmutil`]; without root [Observed: [restic forum][restic-forum]] |
| `mount_apfs -s <snapshot> <volume> <folder>` | Public command, no entitlement mentioned in its man page | [Documented: `man mount_apfs`] |
| Comparing snapshots | **Private.** backupd's `TMSnapshotDiffer`. Nothing in the SDK headers searched | [Observed: binary]; absence from a search of `usr/include` and the framework list |
| `tmutil compare` | Public command; compares the Mac with a backup, or two paths. It has depth and ignore-name options "during iteration", so it appears to walk both sides | [Documented: `man tmutil`]; the walk [Inferred] |
| `diskutil apfs` | Lists and deletes snapshots. No compare | [Documented: `man diskutil`] |
| `CSBackupSetItemExcluded`, `CSBackupIsItemExcluded`, `isExcludedFromBackupKey` | **Public** | [Documented: BackupCore.h, [key][doc-key]] |

**Can an existing Time Machine snapshot be mounted read-only without the entitlement? Probably, with Full Disk
Access.**

- Two restic users run `tmutil localsnapshot`, then `mount_apfs -s …`, then restic on the mounted copy.
  [Observed: [restic #3714][restic-3714], [restic forum][restic-forum]]
- The forum author's script has no `sudo`, and needed Full Disk Access for the program running it. Another user in
  #3714 does use `sudo`.
- `mount_apfs` itself has no snapshot entitlement. [Observed: binary]
- Not verified on macOS 27, nor from a background agent. `man tmutil` says `localsnapshot` covers volumes "included in
  the Time Machine backup", so it may do nothing for someone who doesn't use Time Machine. Oakley describes an
  undocumented `tmutil snapshot` that works without it. [Observed: [Oakley 2026][ecl-2026]]

## 6. Other tools

- **Arq 7** uses FSEvents "so that subsequent backups are fast — only changed files need to be examined", and needs
  Full Disk Access for events on protected folders. [Observed: [Arq][arq-perm]] It backs up from APFS snapshots.
  [Observed: [Arq 7 release][arq-7]] Our own reading of its agent found the snapshot entitlement, and the fallback
  message "timed out waiting for file system events; full scan needed"
  ([findings](../build-records/2026-11-12-v0.1-ui/arq-engine-findings.md)).
- **Carbon Copy Cloner** Quick Update asks FSEvents for folders changed since the task last ran successfully. It does
  a full audit instead if the source, destination or filter changed, if the history doesn't reach back to the *start*
  of the last successful run, or after two weeks without a success. It is off by default. [Observed: [CCC 6][ccc6]]
- **Kopia** reads every folder on every run and reuses only files. A folder always goes through `uploadDirInternal`,
  then `dir.Iterate`. [Observed: source, `snapshot/upload/upload.go` at `097025e`] This settles the point left
  unverified on 25 Nov.
- **restic** has no FSEvents or macOS snapshot support. [#3714][restic-3714] is open. The latest release is 0.20.0.
  PR [#4469][restic-4469] is open with no reviews or comments. [Observed: GitHub, 22 Dec 2026]
- **Backblaze**: still no primary source on how it finds changes on the Mac.

## What this changes in the FSEvents plan

The approach stands: FSEvents history, a restic patch, full walks on doubt. Time Machine, Arq and CCC all do this.

### Adopt

1. **Time Machine's four checks, plus our own.** Store the event ID, event-store UUID, volume UUID and parent snapshot
   ID together, per plan and per source volume. Walk fully if any is missing or doesn't match.
2. **Take the event ID before restic starts**, and store it only when that backup succeeds. Restorey reads live files,
   so a change during the run must be seen again next time. CCC and Apple's guide both work this way round.
3. **Set `FullHistory`**, even though Time Machine doesn't. The cost is some extra events; the header says events can
   otherwise be skipped.
4. **Require `HistoryDone`, with a time limit.** No end marker in time means a full walk. Time Machine and Arq both
   have this time-out.
5. **Use file-level events, and act on folder flags.** A folder event with created, renamed, removed, cloned or
   `MustScanSubDirs` set means walking that whole folder. Moving one folder over another can produce events for the
   folders and none for what is inside. [Inferred; experiment 2]
6. **Walk fully on the first backup after a restart, unless experiment 1 shows it isn't needed.** `kern.bootsessionuuid`
   identifies the boot. This closes the two-minute gap above, and restarts are rare next to hourly backups.
7. **Treat a settings change as doubt.** Sources, exclusions, "Back up anyway" entries, the "skip marked items" switch
   and the restic build all change what a backup should contain without touching the files. Time Machine injects events
   for changed exclusions; a full walk is simpler.
8. **Keep the 14-day full walk.** Time Machine waits 90 days by default.

### Change in the restic patch

The 25 Nov note calls PR #4469 "exactly what we need". **Its skip test is wrong for us.** It reuses a folder's old
contents when the changed-path tree has nothing *below* that folder:

```go
if cdtree != nil && previous != nil && len(cdtree.Nodes) == 0 {
```

A folder that is itself on the changed list, with nothing below it, also has no nodes. So it is reused as if nothing
had changed. [Observed: source, PR #4469 diff; the effect is Inferred, not run] Three states are needed:

| State | Action |
|---|---|
| Not on the list, nothing below it on the list | Reuse the old contents |
| Something below it is on the list | Read this folder, and decide again for each child |
| On the list itself as "rescan" | Walk everything below it, with no reuse |

The patch point and line numbers in the 25 Nov note are for restic 0.19.1. Restorey now builds 0.20.0, so check them.

### Marked items need no separate mechanism

Marking or unmarking an item changes an attribute, which file-level events report (`ItemXattrMod`). The folder is then
read, and restic's existing check runs. A folder newly unmarked isn't in the parent snapshot, so it is walked in full.
[Inferred from the event flags and our restic patch; experiment 3]

### Drop

- **Snapshot comparison.** No public API, and Apple itself went back to FSEvents.
- **Spotlight** for anything a backup depends on.
- **`FSEventsGetLastEventIdForDeviceBeforeTime`.** A stored ID is exact, and Apple's two documents disagree on the
  time format.

### Leave for later

**Backing up from a mounted snapshot.** It would give consistent files, but it isn't needed to find changes. It also
changes the paths restic sees, which affects matching the parent snapshot (already noted in the Arq findings).

### Still unknown

- **Hard links.** A file with two names, changed through one, may give an event for that name only. The other name's
  folder would look unchanged and keep the old contents until the next full walk. backupd has an option named
  `eventsWithMultipleLinksAreFlagged`, so Apple handles this somehow. It matters for tools such as pnpm.
  [Inferred; experiment 4]
- **How far back the history goes** on a busy Mac. If fseventsd prunes it, does the UUID change, or does the replay
  just start later? The second would be a gap none of the four checks catch.
- **fseventsd's reliability on current macOS.** A developer reports runaway memory and stalled notifications on macOS
  26.7.1 with very large build trees. One unconfirmed report, seen as a search extract. [Observed:
  [forum 849819][f-849819]]
- **Whether events reach an agent running as the user** for every folder it can back up.

## Experiments that would settle these

None has been run. Use a spare Mac or a virtual machine for 1, and a scratch APFS volume for the rest.

1. **Unclean shutdown.** Record the event ID and store UUID. Write a numbered file every second, then cut the power.
   After restart, compare the UUID and replay from the stored ID. *Dangerous result:* same UUID, and files on disk with
   no event. Repeat at least 10 times, with 10 s, 60 s and 5 min of writing.
2. **Folder moves.** Make `A/sub/file` and `B/sub/file` with different contents. Delete `A`, rename `B` to `A`, and
   replay. Note whether anything below `A` gets an event. Repeat with a clone (`cp -c`), and a move in from another
   volume.
3. **Marks.** Add and remove the attribute on a file and on a folder. Confirm the replay reports each, and that a
   skipping backup and a full one give the same snapshot.
4. **Hard links.** Link one file into two folders, write through one name, and see which paths are reported.
5. **Protected folders.** Replay from the signed agent with Full Disk Access on and then off, after changing scratch
   files in a protected folder. If access is off, does it say so, or are events just missing?
6. **The backup key.** Set `isExcludedFromBackupKey` on a scratch file and list its attributes with `xattr`.
7. **Pruned history.** Over some weeks, record the UUID and the oldest event a replay from an old ID returns. Try
   `kFSEventStreamCreateDeviceState` here too: it may report how far back the store goes.
8. **Snapshot mounting.** From the signed agent, as the user: `tmutil localsnapshot`, then a read-only
   `mount_apfs -s`. Try it with Time Machine on, off, and never set up.

The owner's snapshot-against-snapshot tests should include cases 2, 3 and 4: those are where a skipping backup would be
wrong without any error.

## Sources that could not be read

- Apple Developer Forums pages wouldn't load, so forum claims rest on search extracts and are marked so.
- lists.apple.com refused or failed. The 2011 thread "using FSevents for backup - is it reliable enough?" is still
  unread, as it was on 25 Nov.
- Apple publishes no documentation of backupd's internals, and no WWDC source for its method was found or searched for
  in depth.

[guide-tech]: https://developer.apple.com/library/archive/documentation/Darwin/Conceptual/FSEvents_ProgGuide/TechnologyOverview/TechnologyOverview.html
[guide-using]: https://developer.apple.com/library/archive/documentation/Darwin/Conceptual/FSEvents_ProgGuide/UsingtheFSEventsFramework/UsingtheFSEventsFramework.html
[guide-sec]: https://developer.apple.com/library/archive/documentation/Darwin/Conceptual/FSEvents_ProgGuide/FileSystemEventSecurity/FileSystemEventSecurity.html
[doc-key]: https://developer.apple.com/documentation/foundation/urlresourcekey/isexcludedfrombackupkey
[doc-icloud]: https://developer.apple.com/documentation/foundation/optimizing-your-app-s-data-for-icloud-backup
[ecl-2018]: https://eclecticlight.co/2018/10/17/how-time-machine-makes-backups/
[ecl-2021]: https://eclecticlight.co/2021/03/17/time-machine-to-apfs-backing-up/
[ecl-2023]: https://eclecticlight.co/2023/03/01/how-does-time-machine-make-a-backup/
[ecl-2024]: https://eclecticlight.co/2024/10/03/understand-and-check-time-machine-backups-to-apfs/
[ecl-excl]: https://eclecticlight.co/2025/05/02/what-isnt-backed-up/
[ecl-2026]: https://eclecticlight.co/2026/09/09/take-control-of-snapshots/
[arq-perm]: https://www.arqbackup.com/documentation/arq7/English.lproj/permissionRequirements.html
[arq-7]: https://www.arqbackup.com/blog/arq-7-released/
[ccc6]: https://bombich.com/kb/ccc6/advanced-settings
[restic-3714]: https://github.com/restic/restic/issues/3714
[restic-4469]: https://github.com/restic/restic/pull/4469
[restic-forum]: https://forum.restic.net/t/utilizing-macos-local-apfs-snapshots-for-restic-backups/4232
[list-2015]: https://lists.apple.com/archives/filesystem-dev/2015/Nov/msg00009.html
[f-89635]: https://developer.apple.com/forums/thread/89635
[f-786595]: https://developer.apple.com/forums/thread/786595
[f-849819]: https://developer.apple.com/forums/thread/849819
