# Plan for 0.3.0

Written 11 Dec 2026, after 0.2.0's changes were ready to tag. **Status: proposed.** The theme below is Claude's
recommendation; the owner was offered three directions (faster backups, restore completeness, scheduling reach) and
had not chosen when this was written. Nothing here is decided until the owner says so, and each numbered item gets its
own design before it is built.

## Theme: backups that don't walk the whole disk every hour

0.2.0 finished restoring without Terminal. What costs the owner time every day is the backup itself: on 24 Nov 2026 a
backup about 80 minutes after the last one took 32 minutes, of which the upload was 4 to 8; most of the rest was
restic walking about 1.66 million files to find 32,000 that had changed. The owner, 25 Nov 2026: "there has to be a
faster way … using an index already on the machine, or an index we create".

### 1. Measure where an hourly backup's time goes

Before designing anything: split a real hourly backup into its phases (the walk, re-reading files whose change time
moved, the upload, the "not for backup" Spotlight lookup, which has given up on every run seen). 0.1.x added per-run
timings for some of this; what is missing is said in the TODO's entry for the 24 Nov run. The design in item 2 depends
on these figures, so it does not start until they exist.

Done when: a table of one week's hourly backups by phase is in `docs/`, and it says how much a perfect "skip unchanged
folders" could save.

### 2. Design: skip folders the system says are unchanged

The research is in [docs/research/2026-11-25-fsevents-change-detection.md](research/2026-11-25-fsevents-change-detection.md):
macOS's file-system event history (FSEvents) can say which folders changed since the last backup, and a small patch
to restic, modelled on restic's PR #4469, would let a backup reuse the previous backup's record of the others without
reading them.

Constraints the owner has already set (27 Nov 2026):

- A missed change may go uncaught for at most two weeks: a full walk at least every 14 days.
- A full walk on any doubt (the event history was dropped, the volume changed, the previous backup is not the parent).
- An off switch.
- Tests that compare a skipping backup with a full one, snapshot against snapshot.

Done when: a design document the owner has approved, with the measurements from item 1 in it. Building it may or may
not fit in 0.3.0; that is decided with the design in hand, not now.

### 3. The "not for backup" lookup that gives up

Each backup asks Spotlight for items apps have marked as not for backup, and on the owner's Mac that lookup has run
out of time on every run recorded (TODO, 24 and 27 Nov 2026), once wrongly logging "there's no earlier list". Find out
whether it is a bug or a real limit, and fix or replace it. It is in this release because it runs in the same window
of time item 1 measures.

## Carried into 0.3.0 whatever the theme

- **The polish batch the owner approved on 20 Nov 2026**, including the Wi-Fi pop-up offering the current network's
  name.
- **Tickets left out of 0.2.0** (TODO, due 22 Dec 2026): 200 failed paths in every status push; the tick-state check
  scanning every ticked root per row; a control character in a path getting the wrong sentence; the restore-ended
  notification posting with the window in front; the wording nits.
- **Tests that fail under load.** Three timing tests and the 180-second time-out of 9 Dec 2026 are still unexplained.
  0.2.0's CI needed four attempts for the same class of reason; a release should not depend on a re-run.
- **A way to test the AppKit column view.** Two of 0.2.0's bugs (a tick box that could not be clicked, a crash on
  showing hidden items) were in code no automated test reaches. A hosted test target, or the scratch harness kept in
  the repository, so the next change there is not checked only by hand.
- **Live checks owed since 0.1** that need the owner at the Mac: a restart during a backup, a wake catch-up after real
  sleep, the Network pane.

## Not in 0.3.0

- **Restoring from another Mac's backups, and the cold-storage thaw flow.** The code path for another Mac looks right
  through adoption but has never been tried. Worth a release of its own (restore completeness), after this one.
- **Wake-to-back-up.** The owner agreed to a spike on 20 Nov 2026, "later". It changes what the app is allowed to do
  (possibly a privileged helper), so it follows the faster-backup work, which reduces how much a missed hour matters.
- **The timeline.** Dropped on 10 Dec 2026 (product design §5.2).

## Order

1. Item 1 (measure), alongside the tests-under-load work, which makes every later CI run trustworthy.
2. Item 3 and the carried tickets, which are small and independent.
3. Item 2's design, for the owner's review.
4. Decide with the owner what of item 2 is built in 0.3.0, then cut the release.
