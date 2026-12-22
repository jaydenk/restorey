# Plan for 0.3.0

Written 11 Dec 2026, rewritten 22 Dec 2026. **Status: scope agreed by the owner on 22 Dec 2026.** Each item gets its
own design before it is built.

## What changed on 22 Dec 2026

The first version of this plan proposed "backups that don't walk the whole disk every hour", from a 32-minute backup
on 24 Nov 2026. Three things were found when the work started:

- That figure is out of date. Backups now take a median of 5 minutes, and skipping unchanged folders could save at
  most about 4 minutes a run ([measurements](research/2026-12-22-backup-durations.md)).
- The "not for backup" Spotlight lookup that timed out was already taken out of backups by commit `84db659`, which is
  in 0.1.0 and 0.2.0. restic checks the mark as it walks.
- How Time Machine finds changes was researched ([write-up](research/2026-12-22-time-machine-change-detection.md)).
  It confirms FSEvents is the only public mechanism and lists what a safe design would need.

The owner agreed not to design the skipping now, and to make 0.3.0 a small release that clears known debts.

## In 0.3.0

1. **The polish batch the owner approved on 20 Nov 2026**, including the Wi-Fi pop-up offering the current network's
   name.
2. **Tickets left out of 0.2.0** (TODO, due 29 Jan 2027): 200 failed paths in every status push; the tick-state check
   scanning every ticked root per row; a control character in a path getting the wrong sentence; the restore-ended
   notification posting with the window in front; the wording nits; and the others listed in the TODO.
3. **Tests that fail under load, and the CI run that hung.** Three timing tests and the 180-second time-out of 9 Dec
   2026 are unexplained, and one CI run on PR #16 ran to the 45-minute limit with no log kept. First step: a watchdog
   in `scripts/ci.sh` that samples a stuck test process and uploads the sample, so the next hang explains itself.
4. **A way to test the AppKit column view.** Two of 0.2.0's bugs (a tick box that could not be clicked, a crash on
   showing hidden items) were in code no automated test reaches.
5. **Why some backups are slow.** 11 of 73 backups took over 10 minutes; the walk itself ran slowly from 13 to 17 Dec
   ([measurements](research/2026-12-22-backup-durations.md)). Find out whether two copies of the app backing up at
   once explains it.
6. **Live checks owed since 0.1** that need the owner at the Mac: a restart during a backup, a wake catch-up after
   real sleep, the Network pane.

7. **A per-plan "Back up automatically" switch.** A plan's schedule can only be an interval; there is no way to stop
   one plan backing up without removing it. The owner needed this on 16 Dec 2026 and agreed to it on 22 Dec 2026.
8. **The menu's lines while a backup runs** (the owner, 22 Dec 2026, during the 0.2.0 walkthrough). "63 of 268 GB" is
   what restic has looked at, not what is being uploaded: it becomes "Checked 63 of 268 GB · 1.2 GB new so far", from
   a total the agent already keeps. The unlabelled "257 GB, 2 weeks ago" (the repository's size, measured only after
   a prune) gives way to when the last complete backup ran.
9. **Updating from inside the app, with Sparkle** (the owner, 22 Dec 2026, who put it in this release). Finder will not
   replace the app while it runs, so an update today means quitting first. Design:
   [in-app updates](superpowers/specs/2026-12-22-in-app-updates-design.md). Releases stop being marked pre-release
   from 0.3.0, which the update feed needs; the app is still described as a beta. 0.3.0 itself is installed by hand,
   as it is the first version that can update itself.

## Proposed, not yet agreed

- **The Folders tab's count of marked items** still asks Spotlight and loses its count on a time-out, and Spotlight
  does not index every mark. Small; fix or drop the count.

## Not in 0.3.0

- **Skipping unchanged folders.** Set aside on 22 Dec 2026, for the reasons above.
- **Restoring from another Mac's backups, and the cold-storage thaw flow.** Worth a release of its own.
- **Wake-to-back-up.** The owner agreed to a spike on 20 Nov 2026, "later".
- **The timeline.** Dropped on 10 Dec 2026 (product design §5.2).

## Order

1. Item 3's watchdog first, since every later change depends on CI being trustworthy.
2. Items 1 and 2, which are small and independent.
3. Items 4, 5, 7 and 8.
4. Item 9, starting with the test of Sparkle's second copy of the app on a spare Mac or a VM.
5. Item 6 with the owner, then cut the release.
