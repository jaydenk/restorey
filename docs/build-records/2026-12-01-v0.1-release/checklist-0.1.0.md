# Release checklist: 0.1.0

The first run of [the release checklist](../../release-checklist.md), on the draft release's DMG
(`Restorey-0.1.0.dmg`, build 388, made by [the v0.1.0 tag run](pipeline.md)). Started 6 Dec 2026 on the owner's Mac,
beside the development build. Steps 1 to 4 were checked on 7 Dec 2026 from the files and logs on that Mac; what each
showed is below.

- [x] **1. The download matches.** Passed. The DMG the owner downloaded in Safari (`~/Downloads/Restorey-0.1.0.dmg`,
  21,521,132 bytes) has SHA-256 `d26fc8b76d0b81925bf48f7c995801cb675834c850ba87e34f15fd0640bb5d69`, the value in the
  draft's `Restorey-0.1.0.dmg.sha256` and in the tag run's record.

- [x] **2. It installs and opens as an ordinary download.** Passed, with one thing only the owner saw (the first-open
  prompt), which the owner confirmed on 7 Dec 2026: macOS showed only its ordinary prompt for a downloaded app.
  - The quarantine flag is present and names Safari: `xattr -p com.apple.quarantine /Applications/Restorey.app` prints
    `01c3;6b12007d;Safari;2A94008E-0AE8-4F2F-9674-F468BBFD1B60`. The DMG in Downloads carries the same download's flag.
  - Not translocated: the running app is `/Applications/Restorey.app/Contents/MacOS/Restorey`, and `app.log` has
    `2026-12-06T04:52:16.817Z INFO App 0.1.0 (388) started at /Applications/Restorey.app`.
  - The agent registered: `app.log` has `Agent health: notFound, unreachable, app 0.1.0 (388), plist changed →
    register`, then `Registered the agent; status is now enabled`; `agent.log` has
    `2026-12-06T04:52:17.834Z INFO Agent started, label com.jaydenkerr.restorey.agent, pid 35274`.
  - The installed app is the notarised build: `spctl -a -vv` says `accepted`, `source=Notarized Developer ID`, team
    X72LEXP4DY; `stapler validate` passes; version 0.1.0, build 388.
  - Seen in passing, not a failure of this step: after the restart on 7 Dec the app opened at login 18 seconds before
    launchd started the agent, so for about ten seconds it judged the agent not running
    (`Agent health: enabled, unreachable … → showNotRunning(canRepair: true)` at 21:28:23Z, then healthy at 21:28:33Z
    without anyone doing anything). The owner doesn't recall the app showing its "not running" message in that time.

- [x] **3. Setup works end to end.** Passed, 7 Dec 2026, from `agent.log` and the run's log; the owner
  confirmed saving the recovery kit, and later copying it off this Mac.
  - "Where backups go" was B2, the development build's bucket (`restorey-full-test`). Check found
    `a repository its password doesn't open` (23:19:02Z); with the password, `a repository with 31 snapshots`
    (23:19:38Z); then `Read 31 snapshots … to adopt its repository` (23:20:33Z).
  - The agent sent the recovery kit to the app (`Sent the recovery kit … (3 secrets)`), and
    `Recovery details confirmed … at setup's Start` followed at 23:21:03Z.
  - The first backup ran from 23:21:59Z to 23:28:00Z and its log
    (`runs/8FBF7111-…/20261206T232159Z-backup.log`) ends
    `Finished: Succeeded, snapshot d1fdd982f61b1cf65cb2e18105f3c66ddfaaef03428393f841ee1393b99f5926`. restic read
    13 GB from disk and wrote 1.6 GB. The agent's state records the run with outcome `success`.

- [x] **4. A real restore.** Passed, 7 Dec 2026, on two restores, with the departures from the step as written listed
  below. The
  owner ran the "Restore Files…" commands in Terminal; the comparisons were run afterwards on the restored tree.
  - Restored: `/Users/kerrj/Documents/FabFilter` only (4,646 files, 22 MB), by adding
    `--include /Users/kerrj/Documents/FabFilter` to the window's restore command. A whole-snapshot restore would have
    been 13 GB or more.
  - Three files whose size and modification time are the same in the restored tree and on this Mac, each compared with
    `diff -r <restored> <original>`; each printed nothing and exited 0:
    - `Presets/Twin 2/Default Sound.ffp` (3,544 bytes)
    - `Presets/Pro-Q 4/Drums/Snare Salvage.ffp` (14,176 bytes)
    - `Presets/Saturn/_Allround/Allround Saturation/Warm Tube Base II - 6 Bands SM.ffp` (3,584 bytes)
  - Beyond the three: `diff -r` of the whole restored folder against `/Users/kerrj/Documents/FabFilter` also printed
    nothing, and both sides hold 4,646 files.
  - Departure 1, the snapshot: restic restored `e11f9466`, not the release app's `d1fdd982`. The window's command asks
    for `latest --host pepper`, and the development build, which backs up to the same repository under the same host
    label, made `e11f9466` at 23:32:38Z, four minutes after the release app's backup ended. So this restore shows the
    release app's commands and the repository work; it does not show that the snapshot the release build wrote reads
    back. The second restore, below, does.
  - Second restore: the owner ran `restic restore d1fdd982 --target ~/Restored --include
    /Users/kerrj/Documents/FabFilter`, naming the release build's snapshot. The same three files, still unchanged in
    size and modification time, each compared clean (`diff -r` printed nothing, exit 0), as did the whole folder
    (4,646 files).
  - Departure 2, the place: the first restore went to `~/Desktop/Restored`, the owner's choice of target; the second
    went to `~/Restored`. Both folders were deleted after the comparisons.
  - Departure 3, `--include`, as above.

- **5. An update keeps working.** Not applicable to 0.1.0: there is no earlier release.

- [x] **6. Publish, or don't.** Published as a pre-release on 7 Dec 2026 (03:29:59Z), on the owner's instruction, after
  steps 1 to 4 passed. Checked afterwards, signed out: the release page answers, and the DMG it serves has SHA-256
  `d26fc8b76d0b81925bf48f7c995801cb675834c850ba87e34f15fd0640bb5d69`, the build the checklist ran on.
