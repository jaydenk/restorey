# Task 3 report: scripts/release.sh (DONE_WITH_CONCERNS)

## Status

DONE_WITH_CONCERNS. Everything up to and including the signed DMG is built and proved with `RELEASE_SKIP_NOTARY=1`.
Every refusal is proved. Step 6a is done and proved. `scripts/ci.sh` passes. **Step 6 hasn't run**: the notary keychain
profile still isn't usable on this Mac (`xcrun notarytool history --keychain-profile restorey-notary` gives exit 69,
"No Keychain password item found for profile: restorey-notary", checked again at Step 6), so there was no real
submission. Notarisation, stapling and the final checks on a stapled DMG have not run for real. I didn't run
`store-credentials`.

One deliberate change from the brief (Step 5, `syspolicy_check`). The details are under "Concerns" below. In short:
`syspolicy_check distribution` never prints `accepted` / `source=Notarized Developer ID`. It also fails ("Notary Ticket
Missing", exit 70) on an app inside a notarised and stapled DMG when the app itself isn't stapled. That is this
release's design, so as the brief worded it, the check could never pass. I tried this on a real third-party DMG of the
same shape (Hex Fiend 2.17.1). The script now reads `syspolicy_check`'s JSON. It allows "Notary Ticket Missing" only
when `spctl` accepts the same app as notarised, and it fails on any other finding above Warning.

## What I built, script by script

- `CHANGELOG.md` (new). Keep a Changelog layout, with the heading `## [0.1.0] - Unreleased`. It opens by saying this
  is an alpha for Apple silicon Macs on macOS 27, then twelve "Added" lines. They come from the README's "What it will
  do" and "Using Restorey", keeping only what v0.1 does on this branch. It leaves out the Time Machine-style browser,
  ntfy/Pushover/webhooks and Glacier, which "Using Restorey" doesn't describe, and the three in-app items from the
  other branch.
- `scripts/changelog-section.sh <version>` (new). Prints the section body after `## [<version>]` (a literal match, so
  `0.1.0` doesn't match `0.1.01`), up to the next `## [` or a link reference (`[x]: url`), with leading and trailing
  blank lines trimmed. If the section is missing it exits 1 with
  `error: CHANGELOG.md has no section for <v> (a heading starting '## [<v>]')`. If it is empty it exits 1 with
  `error: CHANGELOG.md's section for <v> is empty`. Bad usage exits 2.
- `scripts/make-dmg.sh <app> <dmg>` (new, from the spike). Stages with `ditto`, adds a link to `/Applications`, then
  runs `hdiutil create -volname "Restorey" -format UDZO`. It checks its arguments.
- `scripts/release.sh` (new). Everything is a function until the last line, `main` runs only when the file is executed
  (not sourced), and stdout goes to fd 3 so only the DMG's absolute path reaches it.
  - Refusals, in the brief's order and before anything is built or `build/release` is touched: working-tree changes
    (`git status --porcelain`, which includes untracked files); `TAG_VERSION` ≠ `MARKETING_VERSION` (which must be set
    once, X.Y.Z); a missing or empty changelog section; the notary profile, via
    `xcrun notarytool history "${notary_auth[@]}"`, which prints notarytool's own error lines under the message (so a
    network failure isn't mistaken for a missing profile) and is skipped only for `RELEASE_SKIP_NOTARY=1`; and no
    `"Developer ID Application: … (X72LEXP4DY)"` identity in `security find-identity -v -p codesigning`. The DMG is
    signed by that identity's SHA-1, so another team's Developer ID in the search list can't be picked by mistake.
  - Build: `fetch-binaries.sh`, `xcodegen generate`, then the archive exactly as in Task 2 plus
    `CURRENT_PROJECT_VERSION=$(git rev-list --count HEAD)`, under a 20-minute limit (Step 6a iii). Then the export.
    Logs are written to `build/release/archive.log` and `export.log`, and the last 40 lines are shown on failure.
  - Checks on the export, each written to the screen and to `signing-report.txt`: `verify-bundle.sh` (which holds the
    Developer-window symbol check that `ci.sh` applies to Release), `verify-release-signing.sh`, and the export's
    `CFBundleShortVersionString`/`CFBundleVersion` = version/build number (an addition).
  - DMG: `make-dmg.sh`, then `codesign -s <identity SHA-1> --timestamp -i com.jaydenkerr.restorey.dmg`. After that it
    checks the DMG's signature (strict verify, the identifier, the Developer ID authority for X72LEXP4DY, the team and
    a timestamp), then mounts it read-only and checks that it holds exactly `Restorey.app` and an `Applications` link
    to `/Applications` (an addition).
  - `RELEASE_SKIP_NOTARY=1` stops here with a warning on stderr. Nothing goes to stdout, because a DMG path on stdout
    means a release.
  - Notarisation (Step 4): `notarytool submit … --wait --timeout 60m -f json` to `notary-submit.json`, with stderr kept
    in `notary-submit.log`. Whenever the reply has an id, it then runs `notarytool log <id> … notary-log.json`.
    `notary_verdict` decides from the JSON alone. It fails when there is no id, or when the status isn't `Accepted`
    (printing the log's `statusSummary` and every issue's severity, path and message). It also fails on Accepted with
    no log, since the log is always kept, and on a log whose `jobId`/`status` doesn't match. notarytool's exit status
    is only printed.
  - Staple (Step 4): `xcrun stapler staple`, then `xcrun stapler validate -v` (into the report).
  - Final checks (Step 5): `spctl -a -t open -vvv --context context:primary-signature <dmg>`, then, on a read-only
    `hdiutil attach -nobrowse` mount (detached by the EXIT trap and straight after use), `spctl -a -t exec -vvv` on the
    app. Each must show `: accepted` and the line `source=Notarized Developer ID`. Then `syspolicy_check distribution`,
    as described above. Everything goes to `signing-report.txt`.
  - Checksum and notes: `Restorey-<v>.dmg.sha256` (from `cd build/release && shasum -a 256 <name>`, so the file name
    is relative), and `notes.md` (the changelog section, a blank line, then `SHA-256 (Restorey-<v>.dmg): <hash>`).
    The DMG's absolute path goes to stdout.
  - Ctrl-C or TERM: a trap exits 130, and the EXIT trap stops the running archive's whole process tree and detaches
    any mount. Without this, a background xcodebuild in a non-interactive shell ignores SIGINT and would keep running.
- `scripts/test-release.sh` (new; runs in under 5 s). I chose a separate script over `--self-test` so that release.sh
  has no test mode. It sources release.sh and tries `notary_verdict`, `syspolicy_findings_pass` and `run_with_limit`
  on canned input, printing one ok/FAIL line per case. `scripts/ci.sh` runs it as a new step, "Release script checks
  (canned input)", so these paths can't quietly break before their first real run.
- `scripts/verify-release-signing.sh`: Step 6a (i) and (ii) (below), plus a header comment.
- `scripts/ci.sh`: runs `test-release.sh`.
- `README.md`, "Building from source": the new requirement check, and a paragraph on release.sh, the changelog
  section, the time limit, the JSON verdict, the `syspolicy_check` rule and test-release.sh.
- `docs/releasing.md`, "Running it at a desk": item 4 now lists the other outputs (notes.md, notary-log.json,
  signing-report.txt) and says the DMG path is printed. New item 5 covers the 20-minute archive limit and the keychain
  prompt. New item 6 covers `RELEASE_SKIP_NOTARY=1`. These are additions; the page and the script didn't contradict
  each other anywhere.
- `.gitignore`: no change needed, since `build/` covers `build/release`.

## Refusals (all before any build; `build/release` was left untouched each time)

| Case | Command | Message | Exit |
|---|---|---|---|
| Dirty tree | `/bin/bash scripts/release.sh` (4 untracked files) | `error: the working tree has changes; a release is built from a commit`, then the porcelain lines | 1 |
| Tag mismatch | `TAG_VERSION=9.9.9 /bin/bash scripts/release.sh` | `error: the tag says 9.9.9 but project.yml's MARKETING_VERSION is 0.1.0` | 1 |
| No section | in a throwaway detached worktree, with a commit renaming the heading to 0.0.9: `/bin/bash scripts/release.sh` | `error: CHANGELOG.md has no section for 0.1.0 (a heading starting '## [0.1.0]')` | 1 |
| Empty section | same worktree, with a commit leaving `## [0.1.0] - Unreleased` empty | `error: CHANGELOG.md's section for 0.1.0 is empty` | 1 |
| Notary profile | `/bin/bash scripts/release.sh` | `error: no notarytool keychain profile named restorey-notary; run: xcrun notarytool store-credentials restorey-notary --apple-id <Apple ID> --team-id X72LEXP4DY`, then `notarytool: Error: No Keychain password item found for profile: restorey-notary …` | 1 |
| Profile name followed | `NOTARY_PROFILE=some-other-profile …` | the same, naming `some-other-profile` both times | 1 |
| Bad `NOTARY_KEYCHAIN` | `NOTARY_KEYCHAIN=/nonexistent/x.keychain-db …` | the same message, plus notarytool's "The file couldn't be opened because it doesn't exist" | 1 |
| No identity | `RELEASE_SKIP_NOTARY=1 HOME=<empty scratch dir> /bin/bash scripts/release.sh` (with that HOME the search list is only System.keychain, and `security find-identity` shows 0 identities) | `error: no Developer ID Application identity for X72LEXP4DY in the keychain search list` | 1 |

The throwaway worktree was removed afterwards; its commits were never on a branch.

## The `RELEASE_SKIP_NOTARY=1` run

From a clean tree at cb95692: `RELEASE_SKIP_NOTARY=1 /bin/bash scripts/release.sh >stdout 2>stderr`. Exit 0, in
101 s (the archive reused DerivedData; Task 2's 4-minute figure was a cold archive). stdout was empty, as intended for
a skip run. Tail of stderr:

    Restorey 0.1.0 (build 338) from cb95692
    ==> Archive (Release, Developer ID, build 338; about four minutes)
    ** ARCHIVE SUCCEEDED **
    ==> Export (Developer ID)
    ** EXPORT SUCCEEDED **
    ==> Check the exported app
    … verify-bundle: OK build/release/export/Restorey.app
    verify-release-signing: OK build/release/export/Restorey.app   (25 ok: lines)
    CFBundleShortVersionString=0.1.0 CFBundleVersion=338
    ==> Make and sign Restorey-0.1.0.dmg
    Identifier=com.jaydenkerr.restorey.dmg
    Authority=Developer ID Application: Jayden Kerr (X72LEXP4DY)
    Authority=Developer ID Certification Authority
    Authority=Apple Root CA
    Timestamp=2 Dec 2026 at 11:17:41 am
    TeamIdentifier=X72LEXP4DY
    the DMG holds Restorey.app and an Applications link to /Applications
    warning: RELEASE_SKIP_NOTARY=1: stopped after signing build/release/Restorey-0.1.0.dmg. It isn't notarised or stapled, so it isn't a release.

Files produced in build/release: `Restorey-0.1.0.dmg` (20.5 MB), `signing-report.txt`, `archive.log`, `export.log`,
`Restorey.xcarchive/`, `export/`.

I mounted the DMG myself (`hdiutil attach -nobrowse -readonly`): volume name `Restorey`, holding `Applications ->
/Applications` and `Restorey.app`, nothing else. On the app inside: `verify-bundle.sh` gave OK (exit 0) and
`verify-release-signing.sh` gave OK. `codesign --verify --strict` on the DMG: valid on disk, satisfies its DR.

## Notarisation and final checks without Apple

`scripts/test-release.sh`, with canned `notarytool` replies and logs in the real shape (id, status, message;
logFormatVersion, jobId, status, statusSummary, issues), passes all 21 cases:

- notary verdict: Accepted with exit 0 → pass. Accepted with exit 1 → pass (the JSON decides). Invalid with exit 0 →
  fail, and both issues printed. Invalid with exit 1 → fail. "In Progress" (the wait ran out) with no log → fail. An
  id but no status → fail. A non-JSON reply ("Error: HTTP status code: 401 …") → fail, and the reply shown. An empty
  reply → fail. Accepted with no log → fail. Accepted with another job's log → fail.
- syspolicy findings: `{"output": []}` → pass. Only "Notary Ticket Missing" while spctl accepts the app → pass; the
  same while spctl doesn't → fail. A Warning alone → pass. Ticket missing plus a Fatal Codesign Error → fail.
  Non-JSON → fail.
- time limit: `true` → 0, `false` → 1. A tree `bash -c 'sleep 4321 & sleep 4322; wait'` at a 2 s limit → 124 after
  2 s, with no `sleep 432x` left.

I also mutation-tested it. Dropping kill_tree's recursion, having the verdict follow the exit status, and treating
Fatal findings as allowed each turned specific cases to FAIL.

On real tool output:
- `final_checks` on my signed, un-notarised DMG: spctl said `rejected` / `source=Unnotarized Developer ID` →
  `error: Gatekeeper doesn't accept … as a notarised Developer ID disk image`, status 1. `spctl_exec` on the app inside
  it: rejected, status 1. `syspolicy_passes` on it: status 1 (Notary Ticket Missing, and spctl doesn't accept the
  app).
- The same functions on Hex Fiend 2.17.1's DMG (a real notarised DMG, stapled; the app inside isn't): `spctl_open` = 0
  (`accepted`, `source=Notarized Developer ID`), `spctl_exec` on the mounted app = 0, `syspolicy_passes` = 0 (only
  Notary Ticket Missing, allowed because spctl accepts the app).
- The plutil JSON parsing was checked on JSON containing `null`s. A document with `"issues": null` parses, and
  extracting `issues` itself fails, which the code treats as "no issues".

Never run for real (they need Apple): in `notarise`, the `notarytool submit` and `notarytool log` calls and the
handling of their real files (the verdict logic they feed is tested); in `main`, `xcrun stapler staple`,
`report xcrun stapler validate -v`, `final_checks` on a stapled DMG of ours (its parts have run, as above), and the
checksum, `notes.md` and stdout lines that follow.

## Step 6a

- (i) The `get-task-allow` check now requires a `CodeDirectory` line in `codesign -dvv` as well as no `get-task-allow`
  in the entitlements. Proof: on a copy of the export with restic's signature removed (`codesign --remove-signature`),
  it now prints `FAIL: restic: no get-task-allow entitlement (and the signature has a CodeDirectory to read it from)`.
  The old check printed ok there.
- (ii) Each item now gets `codesign --verify --test-requirement="=anchor apple generic and certificate
  leaf[subject.OU] = \"X72LEXP4DY\""`. (The brief's `-R='…'` spelling works only because getopt hands `=…` on; a
  separate `-R="=…"` is a syntax error. I tried both, so the long form is used.) The positive control on
  `build/DerivedData-signed/Build/Products/Debug/RestoreyDev.app` still exits 1 with 12 FAILs, including the three
  kinds `ci.sh` requires (Developer ID authority, secure timestamp, get-task-allow). The requirement check shows ok
  there, since Apple Development certificates carry the same OU. On the fresh export it exits 0 with all 25 `ok:`.
  On the ad-hoc-signed unsigned Release build, the requirement check FAILs for all three items.
- (iii) The archive time limit is `run_with_limit` with a bash watchdog: it polls `kill -0` each second, and at the
  limit writes a marker and stops the process tree, children first, using `pgrep -P`. On reaching the limit, main
  dies with the brief's exact message. Tested on canned commands (above) and on a real
  `xcodebuild … archive` at a 15 s limit: status 124 after 15 s, the log ends `** BUILD INTERRUPTED **`, and
  `pgrep -fl xcodebuild` afterwards shows nothing.

## ci.sh

`/bin/bash scripts/ci.sh`: exit 0 in 644 s, including the new "Release script checks (canned input)" step
(`test-release: OK`) and the positive control on the changed checker. Last lines:

    􁁛 Test run with 7 tests in 3 suites passed after 0.202 seconds.
    ** TEST SUCCEEDED **
    ==> All CI checks passed

(It ran on the working tree that has the final syspolicy/spctl change; the later `hdiutil attach` stderr edit came
after `test-release.sh`'s step, so I ran test-release.sh again afterwards: OK.)

## Files changed

New: `CHANGELOG.md`, `scripts/release.sh`, `scripts/make-dmg.sh`, `scripts/changelog-section.sh`,
`scripts/test-release.sh`. Changed: `scripts/verify-release-signing.sh`, `scripts/ci.sh`, `README.md`,
`docs/releasing.md`.

## Self-review findings (fixed)

- `die` inside `$(marketing_version)` / `$(developer_id_identity)` would have had its message swallowed by the
  command substitution. `die` now writes to stderr.
- `syspolicy_passes` used `local status=$?` after a call that set -e could abort. Now `|| status=$?`.
- At first the Notary Ticket Missing allowance depended on `final_checks` calling spctl first; on its own,
  `syspolicy_passes` passed an un-notarised app (seen on the real DMG). The allowance now asks spctl itself, and a
  canned case covers it.
- `hdiutil attach` stderr is no longer hidden, so a mount failure shows its reason. The cost is hdiutil's deprecation
  notice.

## Concerns

1. **Step 6 not exercised**: the real notarised run, stapling, and the Step 5 checks on a stapled DMG of ours. The
   owner needs to run `xcrun notarytool store-credentials restorey-notary --apple-id <Apple ID> --team-id X72LEXP4DY`.
   After that, with the owner's go-ahead for the first upload, `scripts/release.sh` from a clean tree.
2. **The `syspolicy_check` change from the brief** (Step 5), above. Please confirm. The alternative is to drop
   `syspolicy_check` (the design's step 8 doesn't list it) or to also staple the app before making the DMG, which
   would mean notarising twice. Evidence, from Hex Fiend's notarised and stapled DMG: spctl on the DMG and on the
   mounted app both say `accepted` / `source=Notarized Developer ID`, while `syspolicy_check distribution` on the
   mounted app exits 70 with "Notary Ticket Missing: A Notarization ticket is not stapled to this application."
3. The changelog heading stays `- Unreleased`, as the brief asks. release.sh doesn't require a date, so a tag would
   publish "Unreleased" unless a later task dates the heading.
4. A notary wait that runs out exits with status "In Progress" and no log; running again submits again, as the design
   accepts.

## Commits

- cb95692 release.sh in progress: refusals, build, notarisation and final checks; the changelog; canned tests
- ee8de2f release.sh: a signed, notarised, stapled DMG from a clean commit, refusing a mismatched version or a missing changelog section

Neither commit has a Co-Authored-By line or a session link. The `RELEASE_SKIP_NOTARY=1` run was at cb95692. ee8de2f changes only the syspolicy/spctl link, the hdiutil stderr handling and their canned tests (neither touches the skip path).

---

# Fix report: the ruling on concern 2 (staple the app as well; no syspolicy allowance)

## Status

DONE_WITH_CONCERNS. The only open concern is still Step 6, the real notarised run: the `restorey-notary` profile is
still unusable.

## What changed (commit 308a18d)

- `scripts/release.sh`
  - New order: archive → export → verify-bundle, verify-release-signing and the version check on the export →
    `notarise_app` → make the DMG from the stapled app → sign and check the DMG → notarise the DMG → staple it and
    run `stapler validate -v` → final checks → checksum and notes.
  - `notarise_app` does the following in order:
    - zips the exported app: `/usr/bin/ditto -c -k --keepParent "$APP" build/release/Restorey-app-for-notary.zip`;
    - runs `notarise "$ZIP" "-app"`;
    - deletes the zip (if the run stops before that, the EXIT trap removes it through `ZIP`);
    - runs `xcrun stapler staple "$APP"`;
    - runs `report xcrun stapler validate -v "$APP"`;
    - runs `report scripts/verify-release-signing.sh "$APP"` again on the stapled app.
  - `notarise <file> <suffix>`: one function for both submissions. Every file it writes carries the suffix:
    `notary-submit-app.json`, `notary-log-app.json` and `notary-submit-app.log`/`notary-log-fetch-app.log` for the
    app; `notary-submit.json`, `notary-log.json` and so on for the DMG. The verdict logic is unchanged.
  - Final checks, in order: `spctl` open on the DMG; then, on the read-only mount, `spctl -a -t exec -vvv` on the app
    (accepted, `source=Notarized Developer ID`), `xcrun stapler validate -v` on the app, and `syspolicy_check
    distribution`.
  - The "Notary Ticket Missing" allowance is removed: any finding above Warning now fails. `syspolicy_check` is still
    read from its `--json`. A comment says what a pass looks like: `{"output": []}`, or Warnings only.
  - `RELEASE_SKIP_NOTARY=1` sets nothing up for notarising: no zip, no submission, no staple. It stops after the DMG
    is signed, and its warning now says neither the app nor the DMG is notarised. The header comment describes the
    two-submission flow.
- `scripts/test-release.sh` (26 cases, all ok)
  - syspolicy: "Notary Ticket Missing" now FAILs.
  - New "two submissions" group, with `xcrun` replaced by a shell function that returns canned submit replies and
    writes canned logs:
    - the app's zip is notarised (suffix `-app`), then the DMG;
    - the app's log ends up in `notary-log-app.json` and the DMG's in `notary-log.json`, each with its own jobId, so
      neither overwrites the other;
    - an Invalid verdict on the app makes `notarise` exit 1.
- Documents:
  - Design `release.sh` step 7: the "Only the DMG is notarised and stapled (settled while planning…)" paragraph is
    replaced. It now says the app is notarised and stapled first, then the DMG, because `syspolicy_check
    distribution` fails an unstapled app inside a stapled DMG with "Notary Ticket Missing" (found in Task 3, 2 Dec
    2026), and a stapled app passes Gatekeeper offline. Two submissions, both logs kept.
  - Design step 8: the checks now include `stapler validate` and `syspolicy_check` on the app.
  - Plan, Task 3: Interfaces (both logs; what `RELEASE_SKIP_NOTARY` skips), Step 4 (the two submissions, the zip, the
    staple and the re-check) and Step 5 (spctl, stapler validate, syspolicy_check read from JSON with nothing above
    Warning).
  - Plan, Task 4: the logs artefact now includes `notary-log-app.json`.
  - Plan, Task 9's design-doc item: "only the DMG is stapled" → "the app and the DMG are both notarised and stapled".
  - The plan's Global Constraints have no line about only the DMG being notarised; I searched them and found nothing
    to change. The only such text in the plan was in Tasks 3 and 9, and both are now changed.
  - `docs/releasing.md`, "Running it at a desk": the two submissions, the deleted zip, both logs, and what
    `RELEASE_SKIP_NOTARY` skips.
  - `README.md`: the release.sh paragraph.

Documentation checked: `man ditto` (`-c -k` makes a PKZip archive, `--keepParent` keeps the parent directory's name)
and `man stapler`. stapler supports "code-signed executable bundles such as .app" and UDIF disk images, and its man
page says: "Stapling does not invalidate the code signature … Code-signing a supported file format invalidates any
stapled tickets". That is why the app is stapled before it is copied into the DMG, and why the DMG is signed before it
is notarised.

## Re-proofs

- `scripts/test-release.sh` under /bin/bash: 26/26 ok, `test-release: OK`.
- `RELEASE_SKIP_NOTARY=1 /bin/bash scripts/release.sh` from a clean tree at 308a18d: exit 0 in 91 s, build 340,
  stdout empty. verify-bundle and verify-release-signing passed on the export, the DMG's signature and contents checks
  passed, and the run ended with the new warning. `build/release` holds only archive.log, export/, export.log,
  Restorey-0.1.0.dmg, Restorey.xcarchive and signing-report.txt: no zip and no notary files, so nothing was sent or
  stapled.
- On real files, without uploading:
  - `ditto -c -k --keepParent` on the export gives a zip whose only top-level entry is `Restorey.app/`. Extracted
    with `ditto -x -k`, the app passes `codesign --verify --deep --strict`.
  - Strict `syspolicy_passes`:
    - our unstapled app in the skip-run DMG → 1 (Notary Ticket Missing), and `stapler validate` on it → 65;
    - Hex Fiend's app (unstapled, inside a stapled DMG) → 1. The old allowance passed it, the new rule doesn't;
    - LuLu 3.1.5's app (stapled) → 0, with "syspolicy_check: no findings". `stapler validate`: "The validate action
      worked!", and spctl exec: accepted / Notarized Developer ID.

  This is the pass path a release now needs, shown on a real stapled app.
- `scripts/ci.sh` at 308a18d: exit 0 in 515 s, `test-release: OK`, ending "==> All CI checks passed".

## Never run for real (needs Apple, pending the owner's `store-credentials` and go-ahead)

- `notarise`'s real `xcrun notarytool submit` and `notarytool log` calls, both times. Their wiring and verdicts are
  covered with stubs and canned files.
- In `notarise_app`: `xcrun stapler staple "$APP"`, `stapler validate -v "$APP"`, and the re-run of
  verify-release-signing on a stapled app. The zip line and the zip deletion have run only in the manual check above,
  not inside a full release run.
- In `main`, after the DMG is signed: `notarise "$dmg" ""`, `xcrun stapler staple "$dmg"`, `stapler validate -v
  "$dmg"`, `final_checks` on our own stapled DMG (its spctl, stapler and syspolicy parts have run on other DMGs and
  apps, above), and the checksum, `notes.md` and stdout lines.

## Concerns

1. Step 6 is still pending, as above. A release now makes two uploads to Apple, so the owner's go-ahead covers both.
2. Stapling changes the exported app (it adds `Contents/CodeResources` ticket data). verify-release-signing runs
   again on the stapled app to catch any damage, but it hasn't seen a stapled app of ours yet.

---

# Step 6 attempt (2 Dec 2026): BLOCKED, the notary profile disappeared mid-run

After the controller reported the profile was set up and the owner had said "upload ok", I took these steps:

- **01:14 UTC.** Checked `xcrun notarytool history --keychain-profile restorey-notary`: exit 0. The tree was clean at
  308a18d.
- **01:14:46 UTC.** Ran `/bin/bash scripts/release.sh` (no skip). It got through the notary profile refusal check,
  because the profile was usable at that moment. Then:
  - archive, then export (build 340);
  - verify-bundle OK, and verify-release-signing OK with every check `ok:`;
  - zipped the app.
- **About 66 s into the run.** `notarytool submit` failed before uploading anything:

      ==> Notarise Restorey-app-for-notary.zip: uploads it to Apple's notary service and waits up to 60 minutes
        notarytool: Error: No Keychain password item found for profile: restorey-notary
        notarytool: Run 'notarytool store-credentials' to create another credential profile.
      error: notarytool's reply has no submission id (exit 69), so nothing can be said about notarisation; its reply:

  release exit 1. There was no submission id, so nothing reached Apple. The EXIT trap deleted the zip.
  `build/release` holds archive.log, export/, export.log, notary-submit-app.json (empty), notary-submit-app.log,
  Restorey.xcarchive and signing-report.txt.
- **Straight afterwards.** Ran `xcrun notarytool history --keychain-profile restorey-notary` three times: exit 69 each
  time, "No Keychain password item found". `security find-generic-password` and `dump-keychain` find no notary item in
  the login keychain (no-timeout, unlocked), which is the only user keychain in the search list.

So the stored credential was usable at 01:14 and gone by about 01:16. I don't know why. Possibilities:
- the item was removed or replaced in another session;
- `store-credentials` was run in a context whose keychain this session sees only some of the time, for example a
  data-protection keychain item that `security` can't list, reached through an ssh or other session.

I didn't run `store-credentials` and didn't retry in a loop.

Also fixed (de403c6): with no reply at all, the message used to end in "its reply:" with nothing after it. It now
says `notarytool gave no reply and no submission id (exit N), so nothing was notarised; its messages, if any, are
above`. The canned test is updated: test-release 26/26 ok. ci.sh was not re-run for this one-message change; its last
pass was at 308a18d.

## Needed to continue

The owner runs `xcrun notarytool store-credentials restorey-notary --apple-id <Apple ID> --team-id X72LEXP4DY` again,
in a Terminal on this Mac as this user, and checks that `xcrun notarytool history --keychain-profile restorey-notary`
still succeeds a few minutes later. Then I re-run `scripts/release.sh` from a clean tree.

## Still never run for real

Unchanged from the list above: both real `notarytool submit` and `log` calls, both staples and validates, the
re-check of the stapled app, the DMG's notarisation, `final_checks` on our stapled DMG, and the checksum, notes and
stdout lines. The zip step has now run inside a real release run, and the zip was removed by the trap.

---

# Fix report: review round 1 (commit a4297d8)

The controller's real Step 6 run at de403c6 was Accepted ×2 with nothing to fix (its log:
task-3-step6-real-run.log). For this round I made no further upload. The proofs are canned tests, refusals run for
real, a skip run and ci.sh.

## Important 1: build settings from outside the commit

- **What changed.** Two new refusals in release.sh, before any build, after the clean-tree check.
  - `refuse_unless_local_config_is_team_only` uses `local_config_is_team_only <file>`. If the file exists, it may
    hold only blank lines, `//` comment lines and at most one `DEVELOPMENT_TEAM = X72LEXP4DY` (spacing around `=` is
    free; a last line without a newline is still read). Anything else, including another team, the team set twice or
    an `#include`, gives the brief's message.
  - `refuse_ignored_config_files` runs `git ls-files --others --ignored --exclude-standard Config/`, minus
    `Config/Local.xcconfig`, and gives the brief's message with the names.
- **Canned tests.** Eight cases for the Local.xcconfig rule run on temporary files. Two cases for the ignored-file rule
  run in a throwaway `git init` repository under the test's temporary directory: Local.xcconfig alone isn't reported;
  `Config/Signing.secret` (ignored there) is.
- **Run for real.** The sha256 of Config/Local.xcconfig before was `c20748f3…9e99`.
  - I appended `SWIFT_ACTIVE_COMPILATION_CONDITIONS = $(inherited) LOCAL_ONLY`. `git status` stayed empty.
    `/bin/bash scripts/release.sh` gave `error: Config/Local.xcconfig sets more than DEVELOPMENT_TEAM; a release takes
    its build settings from the commit. Move the other lines out and run again`, exit 1.
  - I restored the file from a `cp -p` copy. sha256 after: `c20748f3…9e99`, byte-identical.
  - I created `Config/.DS_Store`; `git check-ignore` matches `.gitignore:3:.DS_Store`. The script gave
    `error: Config/ holds files git ignores (Config/.DS_Store); a release takes its build settings from the commit`,
    exit 1. I removed the file.
  - build/release was untouched by both refusals.

## M1: clean tree, before and after generating the project

- **What changed.** The check is now `git status --porcelain --untracked-files=normal`. The same check runs again right
  after `xcodegen generate`, as `refuse_if_generation_changed_tree`, which prints `error: generating the project
  changed tracked files: <names>`.
- **Proof.** In a throwaway detached worktree I appended a line to project.yml, sourced release.sh and called the
  function: `error: generating the project changed tracked files: project.yml`, exit 1. The worktree was then
  removed. The real skip run passed this check after its own xcodegen run.

## M2: the time limit escalates to KILL

- **What changed.** `kill_tree` now works in rounds. Each round re-lists the tree under every process known so far
  that is still alive. A child started in the gap is found under its living parent, and one whose parent just died is
  already known. Each round signals the whole set at once: TERM for 5 rounds (1 s apart), then KILL until none is
  left.
  - `run_with_limit` no longer kills the watchdog when the watchdog has fired; it waits for it to finish.
  - Before that change, the new test failed once: the watcher was cut short, and a TERM-ignoring `sleep` was left
    behind.
- **New canned case.** `run_with_limit 2 … /bin/bash -c 'trap "" TERM; sleep 4323 & wait'` gives 124 after 9 s (the
  2 s limit, 5 TERM rounds and the KILL round). Afterwards `pgrep -f "sleep 4323"` finds nothing. The earlier cases
  still pass, and the first still stops at 2 s.
- **Mutation.** With the KILL branch replaced by `:`, `run_with_limit` hangs: the TERM-ignoring parent never dies. I
  stopped the hung run by hand and killed the leftover sleep.

## M3: quiet `stapler validate`

- **What changed.** A new `validate_ticket <path> <what>` writes `xcrun stapler validate <path>`, without `-v`, to the
  report. If that fails, it runs `xcrun stapler validate -v` (the detail goes to stderr only, not the report) and
  stops with `error: <what> has no valid stapled ticket (<path>)`. It is used for the stapled app, the DMG and the app
  inside the mount.
- **Proof.** On Hex Fiend's DMG: status 0, and the report holds two lines ("Processing: …", "The validate action
  worked!"). On our unnotarised DMG: the report holds "does not have a ticket stapled to it.", the `-v` detail went to
  stderr, then `error: the DMG has no valid stapled ticket (build/release/Restorey-0.1.0-unnotarised.dmg)` and a
  non-zero exit.

## M4: a skip run's DMG name; refused in CI

- **What changed.** With `RELEASE_SKIP_NOTARY=1` the DMG is `Restorey-<version>-unnotarised.dmg`. The script says so
  on stderr at the start and again in its closing warning. With `CI` or `GITHUB_ACTIONS` set, it refuses before
  anything else.
- **Proof.** `CI=true RELEASE_SKIP_NOTARY=1 /bin/bash scripts/release.sh` and
  `GITHUB_ACTIONS=true RELEASE_SKIP_NOTARY=1 …` both gave `error: RELEASE_SKIP_NOTARY is for a desk only`, exit 1. For
  the skip run's name, see below.

## M5: clean derived data

- **What changed.** The archive uses `-derivedDataPath "$OUT/DerivedData"`. `build/release` is emptied at the start,
  so every release compiles from nothing.
- **Duration.** The skip run took 108 s at a4297d8 (build 342), against 91 s with the shared DerivedData. archive.log
  shows `build/release/DerivedData` paths and fresh SwiftCompile steps. This Mac is fast, so a 3–4 core runner will
  take longer. docs/releasing.md now says "several minutes" and that every release is a clean build.

## M6: Developer ID requirement

- **What changed.** verify-release-signing.sh now checks
  `anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate
  leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = "X72LEXP4DY"`.
- **Checked against a real requirement.** Its form matches the export's own designated requirement, from
  `codesign -d -r-`: `… (certificate leaf[field.1.2.840.113635.100.6.1.9] /* exists */ or certificate
  1[field.1.2.840.113635.100.6.2.6] /* exists */ and certificate leaf[field.1.2.840.113635.100.6.1.13] /* exists */
  and certificate leaf[subject.OU] = X72LEXP4DY)`. spike-findings Phase B records only the team-based behaviour, not
  the requirement's text.
- **Proof.**
  - Debug positive control: exit 1, with 15 FAILs. The new requirement check fails for all three items, alongside the
    authority, timestamp and get-task-allow FAILs that ci.sh requires.
  - The fresh export from the skip run: `verify-release-signing: OK`, exit 0. `verify-bundle: OK`.

## Covering checks

- `/bin/bash -n` passes on release.sh, test-release.sh and verify-release-signing.sh.
- `scripts/test-release.sh`: 39/39 ok, three runs in a row.
- `RELEASE_SKIP_NOTARY=1 /bin/bash scripts/release.sh` from a clean tree at a4297d8:
  - exit 0 in 108 s, stdout empty, first line `RELEASE_SKIP_NOTARY=1: nothing goes to Apple, and the DMG will be
    build/release/Restorey-0.1.0-unnotarised.dmg, which isn't a release`;
  - both checkers OK on the export;
  - the DMG is signed (Developer ID, X72LEXP4DY, timestamped) and holds Restorey.app and the Applications link;
  - build/release holds no `Restorey-0.1.0.dmg`.
- Debug positive control: as in M6.
- `scripts/ci.sh` at a4297d8: exit 0 in 524 s, `test-release: OK` (39 cases), the positive control passed with the new requirement FAILs among the Debug app's, ending "==> All CI checks passed".

## Documents

- docs/releasing.md, "Running it at a desk": the Local.xcconfig and Config/ rule (item 1), the clean build and its
  duration (item 5), and the skip run's name and CI refusal (item 6).
- Plan, Task 3: the RELEASE_SKIP_NOTARY interface, plus the added refusals listed under Step 2 and marked as added in
  review.
- Design, `release.sh` step 1: the Local.xcconfig rule.
- README: the release.sh paragraph (the new refusals and the clean build).

## Never run for real

Nothing from the earlier list remains: the controller's run at de403c6 ran both submissions, both staples and
validations, and the final checks. Lines changed since then that haven't been through a real notarised run:
- `validate_ticket`'s quiet success path on our own stapled app and DMG (it has run on Hex Fiend's DMG);
- the M2 escalation inside a real stalled archive (it has run on canned trees and, before this round, on a real
  xcodebuild stopped by TERM).
