# Release checklist: 0.2.0

A run of [the release checklist](../../release-checklist.md) on the draft release's DMG (`Restorey-0.2.0.dmg`,
build 466, made by the v0.2.0 tag run 48680817663 from commit `350ae2a`). Run on 22 Dec 2026 on the owner's Mac. The owner did the hands-on steps; what the files and logs showed was read
afterwards with scripts that print fixed log lines, counts and sizes only, never the names of the owner's files.

- [x] **1. The download matches.** Passed on 22 Dec 2026. The DMG downloaded from the draft with `gh`
  (22,190,454 bytes) has SHA-256 `bbf69cde86b429a08aa1326096cbbc81a23a7fa8b8b376c6d49c4f497fb798ad`, the value in the draft's
  `Restorey-0.2.0.dmg.sha256`: `shasum -a 256 -c` printed `Restorey-0.2.0.dmg: OK`.

- [x] **2. It installs and opens as an ordinary download.** Passed. Checked first on the DMG mounted read-only,
  without opening the app:
  - The DMG and the app inside it are the notarised build: `spctl` says `accepted`, `source=Notarized Developer ID`,
    `origin=Developer ID Application: Jayden Kerr (X72LEXP4DY)` for both; `stapler validate` passes for both.
  - `codesign --verify --deep --strict` passes for the app and the bundled `Contents/Helpers/restic`; hardened
    runtime is on; signed 18 Dec 2026.
  - Version 0.2.0, build 466, bundle ID `com.jaydenkerr.restorey`, minimum macOS 27.0, arm64 only (app and restic).
  - The DMG holds `Restorey.app` and a link to `/Applications`.

  Then, by the owner, with a Safari download:
  - The quarantine flag is present and names Safari: `xattr -p com.apple.quarantine /Applications/Restorey.app` prints
    `01c3;6b29f668;Safari;<uuid>`.
  - Not translocated: the running app is `/Applications/Restorey.app/Contents/MacOS/Restorey`, and `app.log` has
    `2026-12-22T04:03:32.535Z INFO App 0.2.0 (466) started at /Applications/Restorey.app`.
  - The installed app is the notarised build: `spctl -a -vv` says `accepted`, `source=Notarized Developer ID`;
    version 0.2.0, build 466.
  - The owner reported the step done and did not describe the first-open prompt; nothing was reported wrong.

  Marked passed on that basis.

- [x] **3. Setup works end to end.** Passed as far as it applies. The release app was already set up from 0.1.0, so
  setup was not repeated. The owner started a backup after the update: it began at 04:04:08Z, took 4 min 21 s, saved a
  snapshot (3,559 new and 1,963 changed files, about 2.0 GB added) and the owner reported it complete.

- [x] **4. A real restore.** Passed. The owner restored three files to Downloads (restore run at 04:10:27Z). A script
  compared each with its original: all three had the original's size and modification time (1,348,914, 2,344,364 and
  2,429 bytes) and identical contents, byte for byte. Not confirmed in this record: that Show restic Commands… named
  the same backup's ID, and that the restored folder was deleted afterwards.

- [x] **5. An update keeps working.** Passed, with a correction to the checklist. Finder would not replace the app
  while it was running, so the owner quit it first; the checklist said to drag the new app over the running one and
  has been corrected.
  - `agent.log`: `2026-12-22T04:03:09.770Z INFO This agent's executable was replaced by an update: finishing the
    restic step in progress, then exiting so launchd starts the new one`, then
    `2026-12-22T04:03:13.714Z INFO Agent started, label com.jaydenkerr.restorey.agent, pid 30557`.
  - The app was not running when the update went in, so the agent restarted itself and `app.log` has no handshake
    lines; the checklist says the `agent.log` lines are the evidence in that case.
  - Full Disk Access still on: the backup of step 3 ran straight after the update and succeeded. The owner reported no
    problem with Keychain prompts or the menu.

- [x] **6. Publish, or don't.** Published by the owner on 22 Dec 2026 (04:14 UTC), as a pre-release:
  https://github.com/jaydenk/restorey/releases/tag/v0.2.0

## New in 0.2.0

The owner was asked to look at these and reported on 22 Dec 2026 that they look good:

- File ▸ Show restic Commands… (⌥⌘R) opens the commands sheet for the backup chosen in Restore Files, and is dimmed
  when no backup is chosen.
- The list of failed items after a restore that fails outright.
- "Connecting…" at a real login, in place of "Backups aren't running" for the first seconds.
- The widened columns in Restore Files in dark mode.
