# Release checklist: 0.2.0

A run of [the release checklist](../../release-checklist.md) on the draft release's DMG (`Restorey-0.2.0.dmg`,
build 466, made by the v0.2.0 tag run 48680817663 from commit `350ae2a`). Started 22 Dec 2026. **Not finished:**
step 1 and the file checks of step 2 are done; steps 2 to 5 need the owner at the Mac, and step 6 is the owner's.

- [x] **1. The download matches.** Passed on 22 Dec 2026. The DMG downloaded from the draft with `gh`
  (22,190,454 bytes) has SHA-256 `bbf69cde86b429a08aa1326096cbbc81a23a7fa8b8b376c6d49c4f497fb798ad`, the value in the draft's
  `Restorey-0.2.0.dmg.sha256`: `shasum -a 256 -c` printed `Restorey-0.2.0.dmg: OK`.

- [ ] **2. It installs and opens as an ordinary download.** Not run. Checked ahead of it on 22 Dec 2026, on the DMG
  mounted read-only and without opening the app:
  - The DMG and the app inside it are the notarised build: `spctl` says `accepted`, `source=Notarized Developer ID`,
    `origin=Developer ID Application: Jayden Kerr (X72LEXP4DY)` for both; `stapler validate` passes for both.
  - `codesign --verify --deep --strict` passes for the app and the bundled `Contents/Helpers/restic`; hardened
    runtime is on; signed 18 Dec 2026.
  - Version 0.2.0, build 466, bundle ID `com.jaydenkerr.restorey`, minimum macOS 27.0, arm64 only (app and restic).
  - The DMG holds `Restorey.app` and a link to `/Applications`.

  That download carries no quarantine flag, so it does not test Gatekeeper's first-open path. Still to do, by the
  owner: the browser download, the first-open prompt, the quarantine flag, not translocated, the agent registering.

- [ ] **3. Setup works end to end.** Not run. The release app is already set up on this Mac from 0.1.0, so this step
  is covered by step 5 unless the owner wants setup repeated from a clean state.

- [ ] **4. A real restore.** Not run.

- [ ] **5. An update keeps working.** Not run. 0.1.0 is installed and running, so this is the first release the step
  applies to.

- [ ] **6. Publish, or don't.** Not decided.

## New in 0.2.0 and not yet run by anyone

Check these during steps 4 and 5:

- File ▸ Show restic Commands… (⌥⌘R) opens the commands sheet for the backup chosen in Restore Files, and is dimmed
  when no backup is chosen.
- The list of failed items after a restore that fails outright.
- "Connecting…" at a real login, in place of "Backups aren't running" for the first seconds.
- The widened columns in Restore Files in dark mode.
