# Final fix wave: report (2 Dec 2026)

Branch `v0.1-release-items`, from b27719c. Nothing pushed, no pull request touched, no workflow started, no tag.
`signing-material.sh` never run; `Config/Local.xcconfig` untouched; nothing in `/Applications`.

## Commits

| SHA | Subject |
| --- | --- |
| f18a0f1 | Copy as restic Command says Terminal needs Full Disk Access; plans.json clears each repository address by field, with the user-info rule the copied command uses |
| 8fa4b74 | release.sh: on a tag, refuse a changelog heading that says Unreleased or isn't dated; notary waits of 25 minutes; changelog-section.sh takes a file and refuses a section with no entries; canned tests for the version, the tag and the changelog; time-limit markers unique to the run |
| 30de5c8 | Release workflow: the tag and branch check moves to check-release-ref.sh, tried against a throwaway repository by test-release.sh; checkout and upload-artifact pinned to commits; the job limit's arithmetic |
| b6eaa6d | Releasing: date the changelog heading in the tagged commit; 25-minute notary waits; what a good dry run's signing report holds, two runner failures and what a dry run can't prove; the plan's speed-test ruling and two argument exceptions; the checklist's build-record folder |

8fa4b74's `test-release.sh` was staged through the index without the workflow-check section (which needs
`check-release-ref.sh`, added in 30de5c8), so each commit's tests pass on their own; that intermediate file was run
in a scratch copy before the commit (`test-release: OK`).

## Per finding

### I1. Changelog heading date

- `scripts/release.sh:129-144` `refuse_unless_changelog_dated <version> [changelog]`: returns at once without
  `TAG_VERSION`; with it, reads the version's heading (same literal-prefix `index(...) == 1` match as
  `changelog-section.sh`), dies with "error: CHANGELOG.md's heading for <version> still says Unreleased; put the release
  date in it and tag that commit" when it contains `Unreleased`, and with "…isn't dated YYYY-MM-DD ('<heading>'); put the
  release date in it and tag that commit" unless the heading is exactly `## [<version>] - YYYY-MM-DD`.
- Called at `scripts/release.sh:444`, right after `changelog-section.sh` (so a missing section keeps that script's
  message) and before the notary profile check, the identity lookup, `rm -rf build/release` and any build. Header
  comment `scripts/release.sh:10-11` documents it under `TAG_VERSION`.
- Canned cases `scripts/test-release.sh` ("the changelog's section and date"): dated heading with a tag passes;
  `Unreleased` without a tag passes (desk/dry run unaffected); `Unreleased` with a tag fails with the exact message;
  with a tag, `2 Dec 2026`, `2026-12-2`, no date, `2026-12-02 (alpha)` and a missing ` - ` all fail.
- RED: before the function existed, the 8 cases failed with `refuse_unless_changelog_dated: command not found`
  (exit 127). GREEN: all pass (see the three runs below).
- Real-repository proof (the current `CHANGELOG.md` still says `Unreleased`, as it should until the tag day):
  `TAG_VERSION=0.1.0 RELEASE_SKIP_NOTARY=1 scripts/release.sh` → "error: CHANGELOG.md's heading for 0.1.0 still says
  Unreleased; put the release date in it and tag that commit", exit 1, nothing built.
- Documents: `docs/releasing.md:138-140` (new step 3 of "Cutting a release": replace `Unreleased` with `date +%F` in
  the commit that will be tagged), `docs/releasing.md:234-236` (desk run, `TAG_VERSION`); release design step 1
  (`docs/superpowers/specs/2026-12-01-v0.1-release-design.md:142-143`); plan Task 8 Files line
  (`docs/superpowers/plans/2026-12-01-v0.1-release.md:256`); README's `release.sh` paragraph.

### I2. Review Focus 4 pinned by tests

(a) `refuse_unless_tag_matches` and `marketing_version` ("the version and the tag" section): matching tag passes; no
tag passes; `9.9.9` gives "error: the tag says 9.9.9 but project.yml's MARKETING_VERSION is 0.1.0"; `0.1.00` is refused
(compared as text); `MARKETING_VERSION` plain and quoted are read; missing and set-twice give "project.yml must set
MARKETING_VERSION exactly once"; `0.1`, `v0.1.0` and `0.1.0-beta` give "project.yml's MARKETING_VERSION is '<value>', not
X.Y.Z". These pin existing behaviour (characterisation tests), so they passed on first run; the helpers `with_tag`
(a `local TAG_VERSION`) and `without_tag` (a subshell `unset`) make them independent of an exported `TAG_VERSION`,
which the release workflow has while `ci.sh` runs.

(b) `scripts/changelog-section.sh` takes `[changelog]` (`:2`, `:9-14`; a relative path is from the caller's folder,
resolved before the script's `cd`), names the file in its messages, and refuses a section of sub-headings alone with
"error: CHANGELOG.md's section for <version> has no entries" (`:38-42`). Cases: section printed without its heading or
the next; missing section; empty section; sub-headings only; `0.1.0` matches neither `## [0.1.01]` nor
`## [0.1.0-beta]`; behind a `0.1.0-beta` section the real `0.1.0` is found; a missing file. RED: all 7 failed with
`usage: changelog-section.sh <version>` (exit 2). GREEN: pass. The real changelog still yields its section
(`scripts/changelog-section.sh 0.1.0` → "The first release: …").

(c) `.github/scripts/check-release-ref.sh` (new, mode 100755 in git:
`100755 5269eaf011c154b0e887fd09edb7ad1e53c15d30`): takes `<event name> <ref> <ref name> <commit>`; the same checks,
messages and order as the old inline step, `::error::` lines on standard error (the runner processes workflow commands
from stderr as from stdout: actions/runner `src/Runner.Worker/Handlers/ScriptHandler.cs:335-336` attaches an
`OutputManager` to both streams, and `OutputManager.OnDataReceived` calls `TryProcessCommand`, checked with `gh api`),
and exactly one stdout line, `TAG_VERSION=<x.y.z>`, for a tag. `release.yml:42-54`: the step runs it with the runner's
own `$GITHUB_EVENT_NAME`, `$GITHUB_REF`, `$GITHUB_REF_NAME` and `$(git rev-parse HEAD)` (the same values the inline
step read; no `${{ }}` in the script), appends the line to `$GITHUB_ENV` when there is one, then `gh --version` as
before. Still the first step after checkout, before `setup-tools` and every step with a secret. The script never
touches `$GITHUB_ENV` itself, so the tests can't write to the real one when `ci.sh` runs inside the release job.
Tests ("the workflow's tag and branch check"), against `origin` and `clone` repositories made in `$WORK` (git run with
a fixed name, `commit.gpgsign=false`, `init.defaultBranch=main`): `v1.2.3` on main passes with "Release 1.2.3 from
<sha>, on main" and stdout exactly `TAG_VERSION=1.2.3`; `v`, `vfoo`, `v1.2`, `v1.2.3.4`, `v1.2.3-rc1`, `" v1.2.3"`,
`"v1.2.3 "` and `1.2.3` refused with the form message; a well-formed tag on a commit off `origin/main` refused with
the "isn't on main" message and nothing on stdout; a push of a branch refused; a manual run from `refs/heads/main`
passes with no `TAG_VERSION`; from `refs/heads/side` refused; `pull_request` refused ("unexpected event"). RED: 16
failed with "No such file or directory" before the script existed. GREEN: pass. Run by `test-release.sh`, which
`ci.sh` already runs.

### I3. Signed Release build with the three items

See "I3: the skip run" below.

### M1. 25-minute notary waits

`scripts/release.sh:288-290`: `--timeout 25m`, the step message "waits up to 25 minutes", and a comment naming the
reason. `release.yml:24-27`: the arithmetic (tests up to ~25, archive ~4, two waits of at most 25: 79, leaving 11) above
`timeout-minutes: 90`, unchanged. Tests (the notarytool stub now records its arguments): "the app's zip is notarised,
and the wait is said to be 25 minutes" and "notarytool is told to wait 25 minutes" (`--wait --timeout 25m `). RED: both
failed showing "waits up to 60 minutes" and `--timeout 60m`. GREEN: pass. Documents that said 60: the release design's
step 7 (`…design.md:162-164`), plan Task 3 Step 4 (`…plan.md:100`); `docs/releasing.md:153-155` and `:238` and the
README now state 25.

### M2. Full Disk Access line in the copied command

`RestoreyCore/Sources/RestoreyCore/App/ResticCommandText.swift:46-49`: the line "# Terminal needs Full Disk Access
(System Settings ▸ Privacy & Security), or restic can’t read some folders and the snapshot is incomplete." after the
marked-items comment, directly before the command; doc comment `:15`. Test
`ResticCommandTextTests.itSaysTerminalNeedsFullDiskAccess` (`Tests/RestoreyCoreTests/App/ResticCommandTextTests.swift:192`):
for a raw plan, a raw plan that doesn't skip marked items and an S3 plan, the line appears once, second to last; the
first line and the command line equal their expected text. RED (`swift test --filter …`): "Expectation failed:
lines.filter { $0 == line }.count == 1" and "…lines[lines.count - 2] == line", 6 issues. GREEN: 14 tests in
`ResticCommandTextTests` pass. README `:177-179`; release design's Copy as restic command list (`…design.md:261-262`).

### M3. plans.json masked by field

- One implementation: `RestoreyCore/Sources/RestoreyCore/Config/AddressUserInfo.swift` (new, internal),
  `AddressUserInfo.hiding(in:as:)` with `.masked` (`<user>:<password>@` / `<user>@`, the copied command's form) and
  `.removed` (user-info and its `@` gone, the report's form). The rule moved there verbatim from
  `ResticCommandText.maskingUserInfo`, which is removed; `ResticCommandText.swift:31` calls it, and so does the report's
  text pass (`DiagnosticReport.swift:78`), which keeps its `://\S*` tokenising as the second layer.
- `DiagnosticReport.removingUserInfo(from:)` (`DiagnosticReport.swift:81-96`) clears every address a `Plan` carries:
  `Repository.raw(repository:)` and `Repository.s3(S3Location).endpoint` (the only two cases of `Repository` in
  `Config/Plan.swift:481-485`; `S3Location.resticRepository` is derived from the endpoint, bucket and prefix). An endpoint
  that wouldn't parse after removal (not expected) is replaced, failing closed. Applied to each plan in `plansJSON`
  before encoding (`:207`).
- Test `DiagnosticReportTests.plansJSONMasksEachRepositoryAddressByField` (`…DiagnosticReportTests.swift:100`): a raw
  plan at `rest:https://sam:hun ter@host/repo` and an S3 plan at `https://AKIAKEY:s3cr%20et@s3.example.com`; `plans.json`
  holds neither `hun`, `ter@`, `AKIAKEY` nor `s3cr`, and decodes to `rest:https://host/repo` and
  `https://s3.example.com`. RED: "Expectation failed: !json.contains("hun")", "…!json.contains("ter@")" and the decoded
  repositories differ (the S3 assertions already passed: the text pass handles user-info without a space). GREEN: 17
  tests in `DiagnosticReportTests` pass. README `:192-194`; release design's Diagnostic report contents
  (`…design.md:281-283`).
- Run history (`RunRecord`) holds no address field; any address in its text is left to the text pass.

### M4. test-release.sh independent of machine state and timing

`scripts/test-release.sh:221-240`: the marker sleeps are `90.<pid>1`, `90.<pid>2`, `90.<pid>3` (`$$` concatenated,
unique among live runs; macOS `sleep` takes fractions), matched with anchored `pgrep -f "^sleep 90\.<pid>[12]$"`. They
end by themselves after 90 s, so a limit that does nothing fails instead of hanging. Bounds: under 30 s for the
TERM case (about 3 s when it works) and under 45 s for the KILL case (about 8 s). Mutation check, three broken copies of
`release.sh` run concurrently in scratch folders (which also exercised concurrent runs):
watchdog marks but kills nothing → 2 FAIL (91 s, 91 s); no KILL escalation → 1 FAIL (91 s); limit never fires → 4 FAIL
(status 0 not 124, twice; 92 s, 91 s). No marker process was left afterwards (`pgrep -fl "sleep 90\."` empty).

### M5. Plan corrections

`docs/superpowers/plans/2026-12-01-v0.1-release.md:29` (Review Focus 2) and `:247` (Task 7 Step 8): the dated ruling
note, verbatim from the brief (`aSpeedTestInFlightDoesNotRefuseIt` exists at
`RestoreyCore/Tests/AgentCoreTests/CacheClearRunnerTests.swift:139`). `:17` (Global Constraints): two stated
exceptions, `notarytool store-credentials --password` and `security import -P`, as in the spec.

### M6. Actions pinned to commits

`release.yml:34` `actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1`; `release.yml:139`
`actions/upload-artifact@cf430e030ddbb5b0abf93d22962f4752f3646cd9 # v7.0.2`. `ci.yml` left as it is.

| Action | `v7` ref object | Type | Matching release tag |
| --- | --- | --- | --- |
| actions/checkout | 3d3c42e5aac5ba805825da76410c181273ba90b1 | commit | v7.0.1 (v7.0.0 is 9c091bb2…) |
| actions/upload-artifact | cf430e030ddbb5b0abf93d22962f4752f3646cd9 | commit | v7.0.2 (v7.0.1 043fb46d…, v7.0.0 bbbca2dd…) |

Commands: `gh api repos/actions/checkout/git/ref/tags/v7 --jq '{ref, type: .object.type, sha: .object.sha}'` (and the
same for `actions/upload-artifact`): both objects are type `commit` (lightweight tags), so no dereference through
`git/tags/<sha>` was needed. `gh api "repos/<repo>/git/matching-refs/tags/v7."` to find the exact release tag on the
same commit. `gh api repos/<repo>/commits/<sha>` confirmed both commits (2026-07-17 and 2026-10-07).

### M7. Checklist path

`docs/release-checklist.md:5-9`: the record goes in `checklist-<version>.md` in the build record of the plan that made
the release, `docs/build-records/<date>-<plan>/`, named as `docs/build-records/README.md` names the others (the date
the plan started, then its short name); for 0.1.0, `docs/build-records/2026-12-01-v0.1-release/checklist-0.1.0.md`.

### Dry-run acceptance checks

- Plan Task 4 Step 5 (`…plan.md:130`): `signing-report.txt` contains exactly two `source=Notarized Developer ID` lines
  (the DMG and the app inside it), followed by the mounted app's staple validation ("The validate action worked!") and
  "syspolicy_check: no findings". The same expectation is now in `docs/releasing.md:168-172` (A dry run, step 2), which
  didn't describe a good dry run before. Order checked against `final_checks` in `release.sh` (spctl on the DMG, spctl
  on the mounted app, `stapler validate` on it, `syspolicy_passes`).
- `docs/releasing.md` "If a dry run fails": third entry (`:191-196`, `override=security disabled`: the runner's
  setting; both notary verdicts and both staple validations still proven; the fix is a deliberate follow-up that
  tolerates that one state on a runner only, not an ad hoc edit), fourth (`:197-199`, DMG attach failure, the
  disk-image note in `ci.yml`: re-run). New "What a dry run cannot prove" (`:203-213`): the tag-format and ancestry
  check on a real tag, `TAG_VERSION` matching (and the heading's date), `gh release create --draft --verify-tag`, and
  that the draft's assets are invisible when signed out (a private window before the checklist, also added as step 7 of
  "Cutting a release").

## I3: the skip run

`RELEASE_SKIP_NOTARY=1 scripts/release.sh` at b6eaa6dfaa981210666bab6c98b0f87672277801 (clean tree), nothing uploaded.

- Build number **364** (`Restorey 0.1.0 (build 364) from b6eaa6d`); the export reads `CFBundleShortVersionString=0.1.0
  CFBundleVersion=364`.
- Duration: about 1 min 51 s, from the signing report's "made 2026-12-02T03:53:45Z" to its last write at
  14:25:36 ACDT (03:55:36Z); `ARCHIVE SUCCEEDED` (archive.log last written 03:55:02Z), `EXPORT SUCCEEDED`. No keychain
  prompt. (My wrapper shell recorded `read-only variable: status` because `status` is reserved in zsh; that was the
  wrapper's last line only. release.sh had finished on its success path, its final warning line, and every artefact
  is present.)
- `verify-bundle.sh` (signatures checked, and its Developer-window scan, which fails a Release app containing
  `DeveloperModel|DeveloperWindowController|DeveloperView`): final line `verify-bundle: OK build/release/export/Restorey.app`.
- `verify-release-signing.sh`: final line `verify-release-signing: OK build/release/export/Restorey.app`.
- DMG: `build/release/Restorey-0.1.0-unnotarised.dmg` (21,584,077 bytes), signed `Identifier=com.jaydenkerr.restorey.dmg`,
  `Authority=Developer ID Application: Jayden Kerr (X72LEXP4DY)`, `Timestamp=2 Dec 2026 at 2:25:33 pm`; "the DMG holds
  Restorey.app and an Applications link to /Applications"; then "warning: RELEASE_SKIP_NOTARY=1: stopped after signing …".
- `otool -L build/release/export/Restorey.app/Contents/MacOS/Restorey`, system frameworks: AppIntents, Foundation,
  AppKit, CoreFoundation, CoreGraphics, CoreServices, CoreTransferable, CryptoKit, LocalAuthentication, PDFKit, Security,
  ServiceManagement, SwiftUI, **SystemConfiguration** (1453.40.1, as expected), plus libobjc, libSystem and the Swift
  runtime libraries in /usr/lib/swift.

## Verification

### 1. Focused (at b6eaa6d)

```
swift test --package-path RestoreyCore --filter ResticCommandTextTests  → Test run with 14 tests in 1 suite passed
swift test --package-path RestoreyCore --filter DiagnosticReportTests   → Test run with 17 tests in 1 suite passed
scripts/test-release.sh run 1: exit 0 / test-release: OK / ok lines 82 / FAIL lines 0
scripts/test-release.sh run 2: exit 0 / test-release: OK / ok lines 82 / FAIL lines 0
scripts/test-release.sh run 3: exit 0 / test-release: OK / ok lines 82 / FAIL lines 0
/bin/bash -n: ok for release.sh, test-release.sh, changelog-section.sh, ci.sh, check-release-ref.sh
shellcheck: check-release-ref.sh, changelog-section.sh, ci.sh clean
shellcheck release.sh test-release.sh: SC1091, SC2001 x3, SC2010, SC2034, SC2059, SC2329 — the same eight findings
  b27719c has (each pre-existing); the two new SC2059 (printf format) were avoided with '%b', and a new SC2034 on
  with_tag's local TAG_VERSION (read by the function it runs) is disabled with a comment
actionlint .github/workflows/release.yml: only 'label "xcode-27" is unknown' (the custom runner label; also reported
  for b27719c's file); clean with that ignored. YAML parse (Ruby YAML.load_file): ok.
```

Every `${{ }}` in `release.yml` re-read: all are in `env:` blocks (secrets, `runner.temp`, `github.token`,
`steps.release.outputs.dmg`) or the `if:` on the draft step; none in a `run:` script, the new step included.

### 2. I3 skip run

Passed: see "I3: the skip run" above.

### 3. scripts/ci.sh

At b6eaa6d, clean tree: exit 0 in 673 s, final line `==> All CI checks passed`. Along the way: `test-release: OK`;
RestoreyCore `Test run with 1480 tests in 107 suites passed … with 1 known issue` (the existing `withKnownIssue`) and
`508 tests in 34 suites passed`; the two GCD starvation tests passed; hosted tests `** TEST SUCCEEDED **`,
`Test run with 7 tests in 3 suites passed`. No unrelated failure, so no re-run was needed.

## Could not do

Nothing in the brief was left undone.

## Concerns

- The new workflow step can only be exercised by GitHub on a real run: the script is tested, but the two lines of
  YAML around it (`tag_env=$(…)`, the append to `$GITHUB_ENV`) run first on the next dry run (dispatch path, no
  `TAG_VERSION`) and on the first tag (push path).
- `CHANGELOG.md` still reads `## [0.1.0] - Unreleased` by design; the owner must date it in the commit that is tagged,
  or the tag's run now stops at "still says Unreleased" (before any build, so cheaply).

## Follow-up: the copied command in interactive shells, and three small items (2 Dec 2026)

Commits: d48cfbc (Copy as restic Command writes its first line and notes as no-op `: …` lines, never `#` comments;
interactive-shell test), bea7212 (real-date check, `# ` headings, DMG-attach note, plan's pinned actions).

### 1–4. Notes as no-op `:` lines

- Root cause confirmed: macOS zsh with no rc files leaves `interactivecomments` off, so a pasted `#` line is a
  command. `ResticCommandText` now writes the first line, the marked-items note and the Full Disk Access note as
  `note(text) = ": " + shellQuoted(text)` (`RestoreyCore/Sources/RestoreyCore/App/ResticCommandText.swift`, `note` beside
  `oneLine`, with the reason in the type's doc comment). The wording of each note is unchanged; `oneLine` still flattens
  line breaks and control characters in the plan's name.
- Harness (`ResticCommandTextTests`, "Pasted into an interactive shell"): each shell is started with `-i` by a small
  `/bin/sh` launcher through `env -i` (PATH, a temporary HOME/XDG folder, `TERM=dumb`, `LANG=en_AU.UTF-8`), in an
  empty folder, reading the pasted text on standard input. Experiment first: on stdin, `zsh -f -i` treats `#` lines as
  a paste does (`zsh: parse error near ')'`, and a name's `; touch` runs). A pty wasn't needed. `LANG` is needed: without
  a locale, bash 3.2's readline (used with `-i` even on a pipe) reads each byte of `“` as a Meta key and mangles the
  input. Terminal always sets a UTF-8 `LANG`.
- The restic path is a stand-in script that appends `run`, one `arg=` line per argument, `RESTIC_REPOSITORY` and
  `RESTIC_PASSWORD` to a record file; a line after the paste appends `end` (an open quote would swallow it). Asserted
  per shell and per name: the record is exactly one run with the backup's arguments (minus `--json` and
  `--cache-dir`), `RESTIC_REPOSITORY=/Volumes/Backup/restic`, `RESTIC_PASSWORD=<repository password>`, then `end`; the
  shell's folder is still empty; stderr has no "parse error", "not found", "unmatched", "syntax error" or "event not
  found". Names: `x; touch injected-a`; ``Mum's Mac & (Work) `touch injected-b` $(touch injected-c) it’s !! !-1 !touch``;
  `Home\ntouch injected-d`.
- `pastedTextWithHashLinesFailsInStockZsh` keeps the harness honest permanently: in that zsh, `[[ -o
  interactivecomments ]]` prints `ic=off`, a `# … (… & …)` line gives `zsh: parse error near ')'`, and a `#` line with
  a `; touch` name leaves a file behind.
- Tests: `pastedIntoAnInteractiveShellOnlyTheCommandRuns` (zsh `-f -i`, bash `--noprofile --norc -i`, sh `-i`) and
  `pastedIntoFishOnlyTheCommandRuns` (`fish --no-config -i`, `.enabled(if: fishPath != nil, "fish isn't installed")`,
  looked for in /opt/homebrew/bin, /usr/local/bin, /usr/bin; it ran here).
- RED on the old text (zsh case only; bash, sh and fish treat `#` as a comment and passed): `something else ran:
  ["injected-a”"]` (the name's `touch` ran: `touch injected-a”`), `zsh: parse error near ')'`, `zsh: unmatched '` (the
  apostrophe in `Mum's` opened a quote), `zsh: no matches found: (restic 0.20.0-restorey.2):`, `zsh: command not found: #`;
  record mismatch and complaints, 7 issues.
- GREEN: `--filter ResticCommandTextTests` 17 tests passed (fish included); `--filter CommandTextRunnerTests` 6 passed,
  `theCopiedCommandBacksUp` among them; `shReadsBackEveryByte` passes. Updated expected strings (first line in
  `theFirstLineNamesThePlanAndVersions`, `aLineBreakInThePlansNameStaysOnTheFirstLine` (renamed from
  …StaysInTheComment), the marked note in `perRunFilesAndTheMarkedSkipAreLeftOutWithANote`, both lines in
  `itSaysTerminalNeedsFullDiskAccess`) to the exact `: '…'` text; no assertion loosened.
- `!`: history expansion is on in these stdin-fed interactive shells (`echo "dq:!!"` expanded to the previous command in
  both zsh and bash), and does not reach inside single quotes in zsh, bash or sh (`: 'a!! b !-1 c!x'` and
  `'x!!y'` stayed literal). `shellQuoted` closes and reopens the quote around an apostrophe (`'\''`), so a `!` is always
  inside quotes; no extra handling needed, and the hostile name pins it.
- fish 4.9.3 (/opt/homebrew/bin/fish): `:` is a builtin that returns 0; `export NAME=value` works; `'it'\''s'` reads
  `it's`. One difference: inside fish single quotes `\\` and `\'` are escapes, so a value holding a backslash reads
  differently (`'a\\b'` is `a\b` in fish, `a\\b` in sh), and a value ending in a backslash would open a quote. The
  copied text's notes and placeholders hold none; a folder or exclusion with a backslash would. Not changed (sh-family
  quoting is the design), noted below.
- Documents: README ("Copy as restic Command": the notes and the first line are no-op `: '…'` lines, safe to paste into
  any shell); release design's Copy as restic command list; UI design §6 Overview actions.

### 5. Real dates

`scripts/release.sh` `refuse_unless_changelog_dated`: after the pattern, `date -j -f %Y-%m-%d "$date" +%Y-%m-%d` must
print the same string (BSD date refuses month 13 and rolls 2026-02-30 to 2026-03-02). Cases: `2026-13-45`,
`2026-02-30` and `2026-02-29` refused; `2028-02-29` passes. RED: the three refusals passed (exit 0). GREEN.

### 6. `# ` headings

`scripts/changelog-section.sh`: a heading is `#`s followed by a space (or `#`s alone), so `#12 The issue numbered 12
is fixed.` under `### Fixed` is an entry. RED: refused with "has no entries". GREEN.

### 7 and the plan

`docs/releasing.md` DMG-attach entry: "Disk images have failed on this runner before (the note in ci.yml …)", without
the unproven desk claim. Plan Global Constraints and Task 4 Step 2.1 note the commit pins (v7.0.1, v7.0.2).

### Checks

`scripts/test-release.sh` twice: `test-release: OK` both; `/bin/bash -n` ok on release.sh, changelog-section.sh,
test-release.sh; shellcheck: changelog-section.sh clean, release.sh + test-release.sh the same eight findings as
b27719c.

### Concerns

- zsh's equals expansion: `displayQuoted` leaves a word of only "safe" characters unquoted, and `=` is in that set, so
  an argument starting with `=` (an exclusion `=foo`, say) is expanded by zsh as `=command` (`zsh: nosuchcmd not found`,
  checked). No current argument starts with `=`, but a person's exclusion could. `displayQuoted` is shared with
  `RestoreCommands`; quoting a leading `=` would be a small follow-up with a test in this harness.
- fish backslash quoting, above.
- `RestoreCommands` (Restore Files, recovery kit) has no `#` lines (checked), so it doesn't share the comment problem.

`scripts/ci.sh` at bea7212, clean tree: exit 0 in 590 s, final line `==> All CI checks passed` (RestoreyCore 1483 tests
passed with the 1 existing known issue, 508 passed, starvation 2 passed, hosted `** TEST SUCCEEDED **`, 7 tests).

## Follow-up 2: fish backslashes, a leading `=`, and the date check (2 Dec 2026)

Commits: 4e68fd2 (shell quoting takes backslashes outside the quotes; quotes a word starting with `=`; paste test
covers names and arguments), b665577 (release.sh's date check uses /bin/date in UTC).

### 1. `shellQuoted`

`RestoreyCore/Sources/RestoreyCore/Restic/ResticInvocation.swift` (`shellQuoted`): one pass over the characters,
`'` → `'\''`, `\` → `'\\'`, everything else as it is. sh semantics unchanged (outside quotes `\\` is one backslash), so
every byte-for-byte test passes unchanged; the rendered text differs only where a backslash is present. Unit pins
(`RestoreCommandsTests.shellQuotingTakesBackslashesOutsideTheQuotes`): `a\'b` → `'a'\\''\''b'`, `ends\` →
`'ends'\\''`, `\\` → `''\\''\\''`, plus a `/bin/sh` round trip for `a\'b`, `ends\`, `\\`, `\'`, `x\'; touch y #` and a
mixed name.

### 2. `displayQuoted`

Quotes any word starting with `=` (`'=/Volumes/x'`); `a=b` and `--exclude=x` stay bare. A word with a backslash was
already quoted (`\` isn't in the safe set), now through the new `shellQuoted`: `a\b` → `'a'\\'b'`. Pinned by
`displayQuotingQuotesALeadingEqualsAndBackslashes`.

### 3. Tests first

- Hostile names added to the paste harness: `a\'; touch injected-e #`, `a\'b`, `ends in a backslash\`, `\\`, and
  `Mum's \ Mac\'s \\ ’n' \`.
- Hostile-argument plan: repository `=/Volumes/Backup/eq`; sources `/Users/me/a\'b`, `/Users/me/ends\`,
  `=/Users/me/eq`; exclusions `/Users/me/x\'y/*`, `/Users/me/z\`. Every option is joined (`--exclude=…`, `--host=…`), so
  only a source after `--` or the repository's value can start with `=`; both are covered. The stand-in must receive
  exactly these bytes and `RESTIC_REPOSITORY=<the plan's repository>` in every shell.
- RED (old quoting): fish `/opt/homebrew/bin/fish --no-config -i`, plan named `a\'; touch injected-e #`:
  `something else ran: ["injected-e"]` (the marker was created); `fish: Unexpected end of string, quotes are not
  balanced` (twice: `a\'b` and the mixed name); for the arguments, `fish: No matches for wildcard
  ''--exclude=/Users/me/x\'\''y/*' '--exclude=/Users/me/z\''` and a record mismatch. zsh: `zsh: /Volumes/Backup/eq not
  found` and `zsh: /Users/me/eq not found` (equals expansion of the export's value and of the source). The 5 new unit
  expectations failed. bash and sh passed (they were already right).
- GREEN: `ResticCommandTextTests`, `RestoreCommandsTests`, `RecoveryKitDocumentTests`, `ResticInvocationTests` and
  `ResticInvocationAcceptanceTests`: 104 tests in 5 suites passed; `CommandTextRunnerTests` 6 passed (with
  `theCopiedCommandBacksUp`); fish included in the paste test.

### 4. Callers

`grep -rn 'shellQuoted\|displayQuoted' RestoreyCore/Sources App Agent` (App and Agent have none):
- `App/ResticCommandText.swift`: the notes, placeholders, exports and the command. Covered by the paste harness; no
  expected string changed (none of the existing fixtures holds a backslash or a leading `=`).
- `Restic/ResticInvocation.swift` `displayCommand` (run logs: environment values and arguments) and the
  `RESTIC_PASSWORD_COMMAND` helper path (`shellQuoted(context.helperExecutable.path)` inside a value restic hands to
  `sh -c`: sh reads the new form identically). `ResticInvocationTests` and the acceptance suite pass unchanged.
- `App/RestoreCommands.swift:53, 63, 65` (Restore Files window and the recovery kit document): repository, revealed
  secret values and host. `RestoreCommandsTests` and `RecoveryKitDocumentTests` pass unchanged.
- Recovery kit digest: computed from plan facts only, not rendered text: `RecoveryKitDocument.digest(for:)`
  (`RestoreyCore/Sources/RestoreyCore/App/RecoveryKitDocument.swift:124-130`: a version tag, plan ID,
  `repository.resticRepository`, `hostLabel`, credential key accounts and `credentialsVersion`), compared by the agent at
  `RestoreyCore/Sources/AgentCore/AgentState+Plans.swift:205`. So this change can't make a confirmed kit read as
  changed; no NEEDS_CONTEXT.
- An already-printed kit stays valid: its old form (`'…\…'`, a backslash inside single quotes) is correct sh, bash and
  zsh, which read a backslash between single quotes as itself. (In fish the old form was wrong for a value with `\'`
  or a trailing `\`; the new one is right in all four.)

### 5. Claims

`ResticCommandText.swift` doc comment, README ("Copy as restic Command"), UI design §6 and the release design now say
exactly what the tests prove: safe to paste into zsh, bash and sh, and into fish, tested when fish is installed.

### 6. Date check

`scripts/release.sh`: `TZ=UTC /bin/date -j -f %Y-%m-%d "$date" +%Y-%m-%d`, with the reason in the comment. Canned cases
pass (`test-release: OK`, twice); spot check under `TZ=Australia/Adelaide` on its DST start day (2026-10-04) passes.

### Addendum: escaping by Unicode scalar (006d836)

- Flaw confirmed, in both forms: a standalone Swift build showed that for `"'\u{301}; touch x"` the old
  `s.replacing("'", with: "'\\''")` and the `for character in s` loop (4e68fd2) both emit scalars
  `27 27 301 3b 20 74…`. The apostrophe is left raw because `'` + U+0301 is one `Character` that isn't equal to `"'"`.
  `"\r\n"` is a single `Character` too.
- Fix (`RestoreyCore/Sources/RestoreyCore/Restic/ResticInvocation.swift`): `shellQuoted` builds a
  `String.UnicodeScalarView`, matching U+0027 and U+005C and appending every other scalar unchanged. `displayQuoted`
  leaves a word bare only if it has scalars, its first scalar isn't `=`, and every scalar is in the safe ASCII set
  (`displaySafeScalars`). `oneLine` already maps `name.unicodeScalars` (so `\r\n` and `\n` followed by U+0301 were
  already flattened); only its comment changed, and a test now pins it.
- Tests:
  - `RestoreCommandsTests.shellQuotingEscapesByScalarNotByCharacter`: scalar-exact forms for `'\u{301}; touch x`,
    `\\\u{301}` and `\r\n`, plus a `/bin/sh` round trip including `x'\u{301}\\\u{301}'`.
  - `displayQuotingDecidesByScalar`: `a\u{301}` and `=\u{301}x` are quoted.
  - `ResticCommandTextTests.lineBreaksInsideGraphemeClustersAreFlattenedToo`: `a\n\u{301}b` → `a \u{301}b`,
    `a\r\nb` → `a  b`, one line.
  - The paste harness gained names `x'\u{301}; touch injected-f #` and `y\\\u{301}'; touch injected-g #`, and exclusions
    `/Users/me/q'\u{301}r` and `/Users/me/s\\\u{301}'t`. It now compares the record as UTF-8 bytes, since `String ==`
    is canonical equivalence.
- RED: the scalar unit test had 5 issues, including `sh` failing on the round trip.
  - `something else ran: ["injected-f"]` in bash, sh and fish: the marker was created by the plan's name.
  - fish: `Unexpected end of string, quotes are not balanced`.
  - zsh: `parse error near ')'` and a record mismatch.
  - `displayQuotingDecidesByScalar` and the `oneLine` test passed on the old code: both were already safe, through
    `Character` set membership and the scalar loop respectively. They now pin that.
- GREEN: `ResticCommandTextTests`, `RestoreCommandsTests`, `RecoveryKitDocumentTests` and the two `ResticInvocation`
  suites: 107 tests in 5 suites passed. `CommandTextRunnerTests`: 6 passed. `scripts/test-release.sh`: OK, twice.

#### Other Character-level text builders (grep over RestoreyCore/Sources, App, Agent)

- `shellQuoted` and `displayQuoted`: affected, fixed here. Their callers (`ResticCommandText`, `displayCommand`,
  `RestoreCommands` for Restore Files and the recovery kit, and the `RESTIC_PASSWORD_COMMAND` helper path) are fixed
  through them.
- `ResticCommandText.oneLine`: not affected; it already iterated scalars.
- `DefaultExclusions.escapedGlob` (exclusion patterns for restic's pattern reader): not affected; it already builds a
  `String.UnicodeScalarView`, escaping `\*?[]` by scalar.
- `CredentialsFile.validateHelperPath` (`RestoreyCore/Sources/RestoreyCore/Secrets/CredentialsFile.swift:70`): affected,
  follow-up, not shell text. `path.contains(where: { $0 == "#" || $0 == ";" })` compares `Character`s, so a `#` or `;`
  followed by a combining mark in the helper's path passes validation and lands raw on the `credential_process` line
  of the S3 credentials INI file, where it could start a comment. The whitespace check above it already uses scalars.
  The path is the app's own install path, so this needs the app installed under such a folder name. The fix is to test
  `unicodeScalars` for U+0023 and U+003B.
- `AddressUserInfo.hiding` (`RestoreyCore/Sources/RestoreyCore/Config/AddressUserInfo.swift`): affected, follow-up,
  secret masking rather than shell syntax. `rest.lastIndex(of: "@")` and `":/?#".contains($0)` compare `Character`s,
  so an `@` followed by a combining mark (`sam:pw@\u{301}host`) isn't found and the user-info isn't masked or removed,
  in the copied command or in `plans.json`. restic, reading bytes, would see the `@`. The copied text is still
  shell-safe, because it is quoted by scalar. The fix is to search `unicodeScalars` for U+0040 and test the separators
  by scalar; it needs its own tests in both renderers.
- `DiagnosticReport` text pass (`://\S*` then `AddressUserInfo.hiding(…, as: .removed)`): not shell text; it inherits
  the `AddressUserInfo` `@`-plus-mark gap above, which is the same follow-up. Whether the regex's `Character`-based
  `\S` changes where a URL token ends was not examined.
- `StorageForm` and other `allSatisfy` uses: validation of form input, not text that a shell or restic re-reads; not
  affected.

### Final checks (006d836)

`scripts/ci.sh` at 006d836, clean tree: exit 0, final line `==> All CI checks passed`. (A run at b665577 was stopped
part-way when the scalar finding arrived, as superseded; it isn't counted.)

## Follow-up 3: the two remaining Character-level checks (65bd7a8)

### 1. `AddressUserInfo` and the report's URL pass

- `RestoreyCore/Sources/RestoreyCore/Config/AddressUserInfo.swift`: `hiding(in:as:)` works on `Array(address.unicodeScalars)`.
  It finds the first `://` by scalar (`indexAfterSchemeSeparator`) and the last U+0040 after it, tests the
  `<user>`-only separators by scalar, and rebuilds through a `String.UnicodeScalarView`. Before, `range(of: "://")`,
  `lastIndex(of: "@")` and `":/?#".contains($0)` compared `Character`s.
- `DiagnosticReport.swift` text pass: the `://\S*` regex runs with `.matchingSemantics(.unicodeScalar)`, so `://`
  followed by a mark is found, and the token ends at a whitespace scalar even when a mark follows it.
- Tests (`Tests/RestoreyCoreTests/Config/AddressUserInfoTests.swift`, new):
  - `anAtWithACombiningMarkStillEndsTheUserInfo`: `.masked` and `.removed` for `rest:https://sam:hunter2@\u{301}host/repo`,
    scalar-exact, with `hunter2` absent as bytes.
  - `aSlashWithACombiningMarkStillStartsTheUserInfo`: `rest:https://\u{301}sam:hunter2@host/repo`.
  - `plainAddressesAreAsBefore`: the six forms the renderers already pin, scalar-exact.
  - `theReportRemovesItByFieldAndInText`: `plans.json` bytes and two log lines through `DiagnosticReport.redact` hold
    neither `hunter2` nor `sam:`.
- RED: 11 issues. `hunter2` survived in the masked copy, the removed form, `plans.json` and the text pass (both
  shapes), and the `://`+mark case went unmasked. `plainAddressesAreAsBefore` passed, as it should. GREEN: all pass. The
  existing pinned outputs in `ResticCommandTextTests` and `DiagnosticReportTests` are unchanged and pass.

### 2. `CredentialsFile.validateHelperPath`

`RestoreyCore/Sources/RestoreyCore/Secrets/CredentialsFile.swift:71`: `path.unicodeScalars.contains { $0 == "#" || $0 == ";" }`.
The messages and every existing test are unchanged. New
`CredentialsFileTests.refusesCommentCharactersCarryingACombiningMark` (`/tmp/a#\u{301}b/agent`, `/tmp/a;\u{301}b/agent`).
RED: "an error was expected" for both. GREEN.

### 3. Sweep

`grep` for `.contains(`, `.firstIndex(of:`, `.lastIndex(of:`, `.split(separator:`, `.replacing(`, `.allSatisfy`,
`.hasPrefix`/`.hasSuffix` and `.range(of:` with `' \ @ # ; : / = \n \r` arguments in RestoreyCore/{Restic, Secrets, Config,
App, Alerts} and AgentCore. Judged in the scope asked (shell text, the credentials file, masking or redacting secrets,
flattening text):
- `ResticInvocation.swift` `shellQuoted` and `displayQuoted`: scalar-based since 006d836. Not affected.
- `DefaultExclusions.escapedGlob` (`:155`, restic exclusion patterns): scalar-based. Not affected.
- `CredentialsFile.swift:67` (whitespace) and `:71` (comment characters): scalar-based. Fixed here.
- `AddressUserInfo.swift`, `DiagnosticReport.swift` URL pass: fixed here.
- `DiagnosticReport.replacingHome` (`:60-74`, home folder → `~`): privacy, not a secret; a mark after the home path makes
  it a different folder name, which is correctly left alone. Not affected.
- `CheckIn.swift:59` (`split(separator: "\n")` of an already-redacted log tail for a `/fail` body): `\r\n` is one
  `Character`, so CRLF lines aren't split and the tail may hold fewer lines. Secrecy is unaffected (redaction runs on the
  whole text first). Not affected.
- `CacheClear.swift:111` (`!name.contains("/")` before an `unlinkat`): `Character`-based, so `/` followed by a mark
  would pass. But names come from the folder's own `readdir` listing, which can never contain `/`. Defence in depth, not
  reachable; optional hardening, not changed.
- `ResticProcess.swift:292/324`: lines split on bytes (`UInt8(ascii: "\n")`), then `hasSuffix("\r")` on the line; `\r`
  is a control and never part of a larger cluster. Not affected.
- `Plan.swift:575/594` (backend name before `:`), `FormValidation.swift:61/97/292` (form input), `UnreadableItems.swift:46`
  and `MenuPresentation.swift:953` (parsing restic's messages for display), and the many path `hasPrefix("/")`/`split("/")`
  uses in Restic/*: classification and display, not shell text, credentials, masking or flattening. Out of the class.
- Redactor (`RestoreyCore/Sources/RestoreyCore/Alerts/Redactor.swift`), checked by a standalone build:
  - Main path: an `NSRegularExpression` alternation (UTF-16), which redacts `secret` followed by U+0301:
    `password=[redacted]U+301 done`. The userinfo pattern also catches `@` followed by a mark.
  - Fallback `literalRedaction` (`:140-153`): uses `s[index...].hasPrefix(secret)` on `Character`s, so a secret
    immediately followed by a combining mark is NOT redacted there. For comparison, `"…secret\u{301}…".replacing("secret",
    with: "•")` also doesn't redact (output `password=secretU+301 done`; `contains("secret")` is false).
  - **Open, not changed:** a leak needs both (a) the secrets' regular expression failing to compile, which is the only
    time the fallback runs (it is built from escaped literals, so in practice only through the test hook), and (b) a
    secret value in a log line immediately followed by a combining mark. The fix would be a scalar- or UTF-16-level
    prefix match in `literalRedaction`, with a test through the test hook.

`scripts/ci.sh` at 65bd7a8, clean tree: exit 0, final line `==> All CI checks passed`.
