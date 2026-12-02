# Task 8 report (documents and polish)

Branch `v0.1-release-items`. Commits: 8535cd9 (documents), ababee7 (polish). Nothing pushed.

## Documents

- `docs/release-checklist.md` (new). Opening paragraphs, the six steps as `- [ ]` boxes, "When a step fails".
  - Step 1: `shasum -a 256 -c Restorey-<version>.dmg.sha256`. `.sha256` is written beside the DMG by `scripts/release.sh:509`.
  - Step 2: DMG holds `Restorey.app` and an Applications link (`scripts/release.sh:319-327`). Quarantine via
    `xattr -p com.apple.quarantine /Applications/Restorey.app`. "Not translocated": `InstallLocation.check` refuses a
    translocated copy or one outside /Applications (`App/InstallLocation.swift:31-36`,
    `RestoreyCore/Sources/RestoreyCore/App/InstallVerdict.swift:17-26`, which also refuses any `AppTranslocation` path
    component); observable: `ps` path under /Applications, and `app.log` line
    `App <version> (<build>) started at <path>` (`App/AgentSupervisor.swift:81`). `agent.log` line
    `Agent started, label <label>, pid <pid>` (`Agent/main.swift:73`).
  - Step 3: setup per README "Using Restorey"; success shown in Overview and History.
  - Step 4: Restore Files commands into `~/Restored`, `diff -r` of three unchanged files (spec §12.4: only files
    whose mtime and size are unchanged are comparable; "nothing comparable" is reported, not passed).
  - Step 5 (marked not applicable to 0.1.0). Quoted exactly:
    - agent.log: `This agent's executable was replaced by an update: finishing the restic step in progress, then exiting so launchd starts the new one`
      (`RestoreyCore/Sources/AgentCore/AgentState+Lifecycle.swift:123`).
    - app.log (AgentSupervisor, `App/AgentSupervisor.swift:236-254`): `Asking the agent to finish any run in progress and exit`,
      `The agent has finished; waiting for launchd to start it again`, `The agent restarted and now runs <version> (<build>)`.
    - Which log the app's lines go to: `App/AppLogEnvironment.swift:5` ("the app's log (`app.log`, the one `AgentSupervisor` writes to)").
    - Spec §8: when the agent restarts itself first (app not running), only the agent.log line appears; the checklist says so.
  - Step 6 and failure: `gh release delete vX.Y.Z --yes` plus `git push origin :refs/tags/vX.Y.Z` (the push matches
    `docs/releasing.md:154`; `--yes` and `--cleanup-tag` exist per `gh release delete --help`), then `git tag -d`.
- `README.md`: status line rewritten (alpha, draft then pre-release after the checklist, Releases link worded for before
  and after, `docs/v0.1-measurements.md` sentence kept). New "Install" section before "Using Restorey": download, check,
  drag to Applications, Apple silicon, macOS 27 (`project.yml:5` `macOS: "27.0"`), first-launch summary linking down, side-by-side
  note, update steps (no in-app updater until v1.0), link to CHANGELOG. The three in-app items' text was already present
  under "Using Restorey" (Copy as restic Command, Create Diagnostic Report, Clear…); not touched.
- `CHANGELOG.md`: three one-line items added; heading still `## [0.1.0] - Unreleased`; `scripts/changelog-section.sh 0.1.0`
  prints 19 lines including the new ones. Deviation from the brief: it said "Settings ▸ Plans ▸ Overview", but the README
  and UI design put Plans in the main window (Settings has General, Notifications, Network only), so the line says
  "a plan's Overview in the main window".
- Product spec `2026-11-09-restorey-design.md`: §9 "Releases" gets a sub-bullet `(release, 2 Dec 2026)` (certificate in
  `release` environment secrets, Apple ID app-specific password, thread 776036, DMG can't be signed with a cloud-managed
  key, app and DMG each notarised and stapled, tag makes a draft the owner publishes after the checklist). §12 item 1 gets
  one `(release, 2 Dec 2026)` bullet pointing at §9, the release design and `docs/releasing.md`. Facts from the release
  design lines 79-92. Surrounding text untouched.
- `docs/build-records/README.md`: entry for `2026-12-01-v0.1-release/` saying `pipeline.md` and `checklist-0.1.0.md` are to come.
  The folder itself is not created.
- UI design: §6.1 (line 234-243), the plan Overview (line 279-281) and the Help menu (line 451) already cover all three
  items; no change.

## Polish

- a. `ResticCommandTextTests.swift` comment corrected to "everything after `://` up to the last `@`, wherever it is"
  (matches `ResticCommandText.maskingUserInfo`, lines 87-98).
- b. `CacheClear.swift`: names decoded with `String(validating:as: UTF8.self)` (stdlib, Swift 6.4.2 here). `entries(of:)`
  returns a `Listing` of `names` and `undecodable`; each undecodable name is added to `failed` (lossy decoding used only
  to name it) and is never acted on, so the clear throws `Incomplete` and reports it. No test added: APFS refuses to
  create such a name (`open(b'a\xff')` gives `[Errno 92] Illegal byte sequence` on this Mac), and the commit message says so.
- c. `scripts/ci.sh`: prints `(full log: build/verify-release-signing-debug.log)` after the `FAIL:` lines.
- Focused tests: `swift test --package-path RestoreyCore --filter "ResticCommandTextTests|CacheClearTests|StatusPathPurityTests"`:
  22 tests in 3 suites passed.

## ci.sh

See the end of this file.

## Not verified / cautious wording

- Nothing about GitHub's publish UI is stated (the checklist says "publish the draft"). The Gatekeeper first-open prompt
  is described only as "ordinary first-open prompt". Whether a quarantined copy dragged into /Applications is translocated
  at first open: `docs/spike-findings.md:346` says a quarantined copy placed in /Applications by `xattr` was still
  translocated in the simulation; the checklist relies on the app's own check and the `ps` path, so a translocated
  result would show as the app refusing to proceed.
- Product spec §3 line 67 ("No restic fork or patches") is already contradicted by the owner's 24 Nov 2026 patch decision
  (§8 line 372 and §12 item 9); left alone as instructed (earlier decisions), but it reads stale.
- `docs/releasing.md` was not edited; its link to `release-checklist.md` now resolves and its step 6 and the checklist's
  failure commands agree.

## ci.sh result (final, run on commit ababee7)

`scripts/ci.sh` exited 0: "All CI checks passed" (RestoreyCore tests, Debug and Release unsigned builds, hosted tests).
Full output was kept at /private/tmp/claude-501/ci-run.log. Whether the signed-Debug positive control (the step item c
changes) ran depends on `Config/Local.xcconfig` being present; see the grep of that log for "full log" in this
session: it is reported below.

Correction to the note above: the signed positive control did run (Config/Local.xcconfig present). Its output ended with
`(full log: build/verify-release-signing-debug.log)` after the 15 `FAIL:` lines. Working tree clean after the run.

## Fix round 1

- Important 1: README Install (about "doesn't see that build's plans") and the checklist's intro and step 3 no longer quote
  "add an existing repository". They say: give setup the repository's location at "Where backups go" (README setup text),
  press Check (`App/Setup/StorageView.swift:34`), enter its password and press "Open Repository" then "Use This
  Repository" on the password step (`App/Setup/PasswordView.swift:70,74`).
- M1: checklist step 2 says to download in Safari or another browser (gh/curl add no quarantine flag), and what
  `xattr -p` printing "No such xattr" means (Gatekeeper's first-open path not tested; download again in a browser).
- M2: the `app.log` line is now "contains, from the minutes you opened the app, a line like ...".
- M3: `CacheClear.entryName(_ bytes: [UInt8]) -> String?` (internal) wraps `String(validating:as:)`; `entries(of:)` uses
  it; `.`/`..` skipping stays in `entries(of:)` (covered indirectly: the clear tests keep the folder and never touch
  the sibling folder, which would fail if `.`/`..` were acted on; no direct test, since readdir can't be faked).
  Test `anEntryNameIsOnlyValidUTF8` (`[0x61,0xFF]` nil, ASCII, multi-byte valid, truncated sequence nil, empty "").
  RED: `CacheClearTests.swift:32:28: error: type 'CacheClear' has no member 'entryName'`.
  GREEN: `swift test --filter "CacheClearTests|StatusPathPurityTests"`: Suite CacheClearTests passed, Suite StatusPathPurityTests
  passed, "Test run with 10 tests in 2 suites passed"; `swift build --package-path RestoreyCore`: Build complete.
- M4: product spec §3 "No restic fork or patches" line gets "(superseded, owner 24 Nov 2026: one small patch is carried;
  see §8 "Pinned version" and §12 item 9)". References checked: §8 line 372 (Pinned version) and §12 item 9 (line 496).
- M5: README Install step 1 begins "Once a pre-release is published, it is on the Releases page: ...".
- M6: release design "Where" for Copy as restic Command now says a plan's Overview in the main window, with "(corrected
  2 Dec 2026: Plans is in the main window, not Settings)". Clear's Where line said a "Cache" row; the app's label is
  "restic’s cache" (`SettingsGeneral.cacheRowLabel`), corrected with a dated note. Diagnostic report line (Help menu and
  Settings ▸ General) is right (`App/MainMenu.swift:112-117`). `docs/superpowers/plans/2026-12-01-v0.1-release.md` has no
  "Settings ▸ Plans" (grepped `Settings.{0,6}Plans`), so no change there.
- M7: README lines 177 and 193 (the diagnostic report and Clear items) now use ▸; other `→` paths left alone.
- Checks: `scripts/changelog-section.sh 0.1.0` prints 19 lines; `awk 'length > 120'` on docs/release-checklist.md leaves only
  the one quoted log line inside a code block. ci.sh not rerun (CacheClear change is the helper extraction only).
