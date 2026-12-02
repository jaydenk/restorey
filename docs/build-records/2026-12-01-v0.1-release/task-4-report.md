# Task 4 report (Steps 1–4)

Branch `v0.1-release`, base a4297d8. Commits:
- 3032576 CI: Xcode 27 and the pinned XcodeGen and Go installs move, verbatim, to a composite action (setup-tools) the release workflow will share
- d24013c Release workflow: a tag vX.Y.Z on main makes a signed, notarised DMG on a draft pre-release; a manual run from main is a dry run that keeps no DMG; the signing material is proved before the tests
- 67cd0f7 Release workflow: say that the .p12 password is the other secret passed as an argument (security import has no other way)
- bcbf701 Release workflow: the signing material is checked and removed before the tests, installed afresh for release.sh only and removed straight after it; the key is non-extractable and for codesign only; one script for the keychain and profiles (the controller's mid-task change, below)

Pull request: https://github.com/jaydenk/restorey/pull/6 (not merged; no dry run started; no tag pushed).

## Step 1: the composite action

`.github/actions/setup-tools/action.yml` (`runs: using: composite`) holds "Select Xcode 27", "Install XcodeGen 2.46.0"
and "Install Go 1.27.4", moved verbatim from `ci.yml` (URLs, SHA-256 digests, comments); each `run` step gained
`shell: bash`. Checked mechanically: the old `ci.yml` lines 13–35 and the action's steps are identical once
indentation and the `shell:` lines are stripped (`diff` printed nothing). Everything installs under `$RUNNER_TEMP`.
`ci.yml` now checks out and `uses: ./.github/actions/setup-tools`; its timeout, `scripts/ci.sh` step and both
failure-log steps are unchanged.

CI after that commit: https://github.com/jaydenk/restorey/actions/runs/46790655509 — **success** (checkout, setup-tools,
Run the CI checks: success; failure-log steps skipped). No rerun needed.

## Step 2: `release.yml`, step by step (as at bcbf701)

Workflow level: `on: push: tags: ['v*']` and `workflow_dispatch`; `permissions: contents: write`;
`defaults.run.shell: bash` (GitHub's `bash --noprofile --norc -eo pipefail`). One job `release`: `runs-on: xcode-27`,
`environment: release`, `timeout-minutes: 90`, `concurrency: {group: release, cancel-in-progress: false}`.

1. **`actions/checkout@v7`**, `fetch-depth: 0` (build number = commit count; main's history for the tag check),
   `persist-credentials: false` (my addition: the write-scoped job token isn't left in `.git/config` while `ci.sh`
   and `release.sh` run; the repository is public so the fetch of main needs no token; `gh` gets the token on its own
   step only).
2. **Check the tag or branch** — first, before any tool or secret. Push: ref must be `refs/tags/*`, tag must match
   `^v[0-9]+\.[0-9]+\.[0-9]+$` (else `::error::` naming it); `git fetch --no-tags origin
   +refs/heads/main:refs/remotes/origin/main` explicitly; `git merge-base --is-ancestor HEAD origin/main` (HEAD, so an
   annotated tag's object SHA can't confuse it); then `TAG_VERSION=${tag#v}` to `$GITHUB_ENV`, only after the regex
   has validated it. Dispatch: `GITHUB_REF` must be `refs/heads/main`. Any other event fails. Ends with `gh --version`,
   so a dry run proves `gh` is on the runner. Uses `GITHUB_*` variables, no `${{ }}` in the script. Unchanged by the
   controller's change.
3. **`./.github/actions/setup-tools`.**
4. **Check the signing credentials** — `.github/scripts/signing-material.sh check`, all seven secrets in its `env:`.
   Installs everything into a throwaway keychain and proves it (below), then removes it all through an EXIT trap on
   every exit path. Fail-fast for a wrong `.p12` password, a wrong or misnamed profile, or refused notary
   credentials, with nothing signing-related on the machine afterwards.
5. **Run the CI checks** (`scripts/ci.sh`) with no signing material present (no keychain, no profiles, search list
   as the runner had it).
6. **Install the signing material** — `signing-material.sh install`, afresh (new keychain, new random password), the
   seven secrets in its `env:`.
7. **Check the working tree is clean**: `git status --porcelain --untracked-files=normal` (release.sh's flags);
   non-empty prints the changes and fails, blaming the workflow. Why it should pass: the setup action and the script
   write only under `$RUNNER_TEMP` and `~/Library`; `ci.sh` writes `build/`, `vendor/`, `Restorey.xcodeproj`,
   `RestoreyCore/.build` (all ignored), Go's cache under `~/go`, nothing in `Config/`; RestoreyCore has no package
   dependencies (no `Package.resolved`). One unknown: whether `swift test` writes into `RestoreyCore/.swiftpm/` on a
   fresh machine (not ignored; locally only an empty `xcode/` folder, which git doesn't see). This step would name it.
8. **Build, sign, notarise and staple the DMG** (`id: release`): `dmg=$(scripts/release.sh)` with
   `NOTARY_KEYCHAIN: ${{ runner.temp }}/release.keychain-db`; `NOTARY_PROFILE` default; `TAG_VERSION` from
   `$GITHUB_ENV` on a tag only; `RELEASE_SKIP_NOTARY` never set. The DMG path (release.sh's only stdout) to
   `$GITHUB_OUTPUT`.
9. **Remove the signing material**, `if: always()`, straight after release.sh: `signing-material.sh remove` (no
   secrets). Everything after it runs with no signing material on the machine.
10. **Create the draft release**, `if: github.event_name == 'push' && github.ref_type == 'tag'`: `gh release create
    "$GITHUB_REF_NAME" --draft --prerelease --verify-tag --title "Restorey ${TAG_VERSION}" --notes-file
    build/release/notes.md "$DMG" "$DMG.sha256"`, `GH_TOKEN: ${{ github.token }}`, the DMG path via
    `DMG: ${{ steps.release.outputs.dmg }}` in `env:`.
11. **Keep the logs and the signing report**, `if: always()`, `actions/upload-artifact@v7`, `release-logs`, 7 days,
    explicit top-level paths: `build/release/*.log`, `signing-report.txt`, `notary-log-app.json`, `notary-log.json`,
    `Restorey-*.dmg.sha256`. `*` in @actions/glob doesn't cross directories, so nothing under `DerivedData/`, the
    archive or the export can match, and no pattern matches the `.dmg`.
12. **Remove any signing material left**, `if: always()`, the backstop: runs `remove` if the script exists; tolerant
    of everything being gone.

### `.github/scripts/signing-material.sh` (new, 0755, bash 3.2-safe, shellcheck clean)

Reads secrets only from the environment, under the secrets' own names, plus `KEYCHAIN_PATH` and `RUNNER_TEMP`.
Working files under `$RUNNER_TEMP/signing-material/`.
- `install`: refuses if any of the seven secrets is empty (naming the secret) or the keychain already exists; saves
  the current user search list; `openssl rand -hex 24` password, `::add-mask::`ed, never leaving the process;
  create-keychain, set-keychain-settings `-lut 21600`, unlock-keychain; `.p12` via `printf | base64 --decode` to a
  file, `security import "$certificate" -P "$DEVELOPER_ID_P12_PASSWORD" -x -t cert -f pkcs12 -k "$KEYCHAIN_PATH" -T
  /usr/bin/codesign` (`-x` and `-T` checked in `man security`, import section: "-x Specify that private keys are
  non-extractable after being imported", "-T appPath Specify an application which may access the imported key"), the
  file deleted at once; set-key-partition-list `-S apple-tool:,apple:`; search list set to our keychain then the saved
  entries; **proof** `find-identity -v -p codesigning "$KEYCHAIN_PATH"` contains `"Developer ID Application: …
  (X72LEXP4DY)"` (regex checked against this Mac's real output: 1 match); each profile decoded, UUID and Name read with
  `security cms -D | plutil`, **Name must equal** `Restorey Developer ID` / `Restorey Agent Developer ID`, copied as
  `<UUID>.provisionprofile` to `~/Library/Developer/Xcode/UserData/Provisioning Profiles` and
  `~/Library/MobileDevice/Provisioning Profiles`, paths recorded, decoded file deleted; `notarytool store-credentials`
  then **proof** `notarytool history --keychain-profile restorey-notary --keychain "$KEYCHAIN_PATH" >/dev/null`.
- `remove`: deletes the keychain if present, restores the saved search list (minus our keychain), deletes every
  recorded profile copy, removes the working folder, and fails only if our keychain is still in the search list.
  Missing pieces are fine; a failing delete or restore is a `::warning::`.
- `check`: `trap remove EXIT; install`.

## Step 3: the secrets check

```
$ grep -n 'secrets\.' .github/workflows/release.yml
78:          DEVELOPER_ID_P12_BASE64: ${{ secrets.DEVELOPER_ID_P12_BASE64 }}
79:          DEVELOPER_ID_P12_PASSWORD: ${{ secrets.DEVELOPER_ID_P12_PASSWORD }}
80:          PROFILE_APP_BASE64: ${{ secrets.PROFILE_APP_BASE64 }}
81:          PROFILE_AGENT_BASE64: ${{ secrets.PROFILE_AGENT_BASE64 }}
82:          NOTARY_APPLE_ID: ${{ secrets.NOTARY_APPLE_ID }}
83:          NOTARY_PASSWORD: ${{ secrets.NOTARY_PASSWORD }}
84:          NOTARY_TEAM_ID: ${{ secrets.NOTARY_TEAM_ID }}
95:          DEVELOPER_ID_P12_BASE64: ${{ secrets.DEVELOPER_ID_P12_BASE64 }}
96:          DEVELOPER_ID_P12_PASSWORD: ${{ secrets.DEVELOPER_ID_P12_PASSWORD }}
97:          PROFILE_APP_BASE64: ${{ secrets.PROFILE_APP_BASE64 }}
98:          PROFILE_AGENT_BASE64: ${{ secrets.PROFILE_AGENT_BASE64 }}
99:          NOTARY_APPLE_ID: ${{ secrets.NOTARY_APPLE_ID }}
100:          NOTARY_PASSWORD: ${{ secrets.NOTARY_PASSWORD }}
101:          NOTARY_TEAM_ID: ${{ secrets.NOTARY_TEAM_ID }}
```

Lines 78–84: the `env:` of "Check the signing credentials"; lines 95–101: the `env:` of "Install the signing
material". No other step takes a secret (release.sh's step: `NOTARY_KEYCHAIN`, a path; the remove steps:
`KEYCHAIN_PATH`). In the script: the base64 values go `printf '%s' … | base64 --decode > file` (printf is a builtin,
no argv; never stdout); `DEVELOPER_ID_P12_PASSWORD` → `security import -P` (**see Concerns 1**); the three notary
values → `store-credentials` arguments (the stated exception). The emptiness check prints only names. No `set -x` in
the workflow or the script; no echo of a secret or decoded value; the one echoed generated value is the keychain
password's `::add-mask::` line (consumed by the runner). `gh secret list --env release --repo jaydenk/restorey`
lists all seven names; the environment's policies are branch `main` and tag `v*`.

## Validation

- `actionlint` (Homebrew, with shellcheck): `release.yml` clean, ignoring only the custom runner label
  (`-ignore 'label "xcode-27" is unknown'`). `ci.yml`: the same label plus a pre-existing SC2024 in the untouched
  "Save the disk and mount log" step. `shellcheck .github/scripts/signing-material.sh`: clean; `/bin/bash -n`: ok.
- `ruby -ryaml -e 'YAML.load_file(…)'` parses `release.yml`, `ci.yml`, `action.yml`.
- Every `${{ }}`: `runner.temp` in step-level `env:` only (runner context isn't allowed in job-level `env`), the
  `secrets.*` above, `github.token` and `steps.release.outputs.dmg` in the release step's `env:`. None in any `run:`
  text. `if:` conditions: `always()` ×3 and `github.event_name == 'push' && github.ref_type == 'tag'`.
- Ref check, extracted from the YAML and run under `/bin/bash` 3.2 and bash 5: `v`, `vfoo`, `v1.2`, `v1.2.3x` →
  "isn't of the form vX.Y.Z", exit 1; `v0.1.0` at 3032576 (off main) → "isn't on main"; push to `refs/heads/main` →
  refused; dispatch from `refs/heads/feature` → refused; dispatch from main → passes, no `TAG_VERSION`; `v0.1.0` in a
  scratch clone at main's tip → passes, `TAG_VERSION=0.1.0`.
- Script, non-mutating paths under both bashes: `check` with no secrets → names `DEVELOPER_ID_P12_BASE64`, exit 1;
  with `NOTARY_PASSWORD` empty → names it, exit 1 (trap ran, nothing left); `remove` with nothing installed → exit 0;
  no `KEYCHAIN_PATH` → refused; unknown subcommand → usage, exit 2; this Mac's search list identical before and
  after. I did not run `install` here: it would rewrite the owner's real keychain search list.

## What only the probe (or the first tag) can show

The release job can't run from a branch or a pull request, so none of this has run:
1. The secrets decode to a valid `.p12` and two profiles named as expected.
2. `security import -P … -x -t cert -f pkcs12 -T /usr/bin/codesign` accepts the owner's `.p12` (RC2-40 legacy) on
   the runner.
3. **The key, imported with `-x` and `-T /usr/bin/codesign` instead of `-A`, is usable by `xcodebuild archive`'s and
   the export's signing with no prompt** (with the `apple-tool:,apple:` partition list). If not, the archive stalls
   and release.sh's 20-minute limit trips, or codesign errors; the fallback is `-A` in place of `-T /usr/bin/codesign`
   (keep `-x`, or drop it too if the export needs it).
4. `find-identity -v` reports the identity **valid**. If the runner lacks Apple's Developer ID G2 intermediate it
   would say 0 valid; the fix would be importing Apple's `DeveloperIDG2CA.cer` into the keychain.
5. Xcode 27 finds the profiles by name in `UserData/Provisioning Profiles`.
6. `store-credentials` and `notarytool history` succeed, twice (check and install), and release.sh's
   `--keychain "$NOTARY_KEYCHAIN"` reaches the stored profile.
7. `check`'s trap leaves no keychain, profile or search-list entry (its log lines "Deleted …"), and `ci.sh` then
   passes and leaves a clean tree (the `.swiftpm` question).
8. release.sh's notary waits, stapling and Gatekeeper checks; `signing-report.txt` ending with the two
   `source=Notarized Developer ID` lines.
9. "Remove the signing material" deletes the keychain and four profile copies; the backstop finds nothing; the
   artefact holds exactly the named files, no DMG.
10. Only on the first tag (a dry run never reaches them): the tag check on a real tag push, `TAG_VERSION` reaching
    release.sh, and `gh release create --draft --prerelease --verify-tag` with `contents: write` (the dry run shows
    only `gh --version`).

## Pre-push check

Before the first push, `git log --oneline origin/main..HEAD`: 12 commits (5817575 … a4297d8: design, plan,
releasing guide, signing settings, release.sh). `git diff --stat origin/main..HEAD`: 14 files (CHANGELOG.md,
Config/Base.xcconfig, Config/ExportOptions.plist, README.md, docs/releasing.md, the plan and design, project.yml,
scripts/changelog-section.sh, ci.sh, make-dmg.sh, release.sh, test-release.sh, verify-release-signing.sh). The
added lines grepped for `/Users/`, the user name, email addresses, `xxxx-xxxx-xxxx-xxxx`-shaped passwords,
private-key headers, tokens and literal `password=` values: only placeholders (`<Apple ID email>`, the literal format
note `xxxx-xxxx-xxxx-xxxx`, `<repository password>`). ExportOptions.plist holds the team ID and profile names, public
in every signature. Nothing private.

## Pull request

https://github.com/jaydenk/restorey/pull/6, "v0.1 release pipeline: a signed, notarised DMG on a draft release".
Body: what it adds, how it was verified (positive control; the 2 Dec desk run at de403c6; ci.sh in CI; actionlint and
the local ref checks), what comes next (a dry run from main). No footer, session link, emoji or @-mention.
CI at the final commit bcbf701: **still pending at hand-back** (PR run https://github.com/jaydenk/restorey/actions/runs/46794498235 queued behind four earlier runs of d24013c and 67cd0f7 on the 3–4-core runner pool). The only completed run on the branch, 46790655509 at 3032576 (composite action), was green. Since then only `.github/` YAML, the new script and docs changed; `scripts/ci.sh` itself is untouched.

## Files changed

- `.github/actions/setup-tools/action.yml` (new)
- `.github/workflows/ci.yml` (uses the action)
- `.github/workflows/release.yml` (new)
- `.github/scripts/signing-material.sh` (new)
- `README.md` ("Building from source": one paragraph on the workflow pointing at `docs/releasing.md`'s "Cutting a
  release" and "A dry run"; the section already linked releasing.md for signing and the desk run, not for the
  workflow, so not a duplicate)
- `docs/releasing.md` ("Cutting a release" step 5: the step order — credentials checked first and removed, tests,
  material installed afresh, build, material removed, draft)
- `docs/superpowers/specs/2026-12-01-v0.1-release-design.md` (workflow section: new step order, the script, the key
  options, and both argument-borne secrets stated as exceptions — it had said `store-credentials` was "the one
  place")

Otherwise `docs/releasing.md` matched the workflow ("Actions ▸ Release ▸ Run workflow", vX.Y.Z on main,
MARKETING_VERSION, draft pre-release, 7-day logs/SHA-256/signing report, no DMG).

## Self-review findings (fixed)

- An `[[ … ]] && listed+=(…)` ending a loop body could give the loop a non-zero status under `-e`; now an `if`.
- `gh --version | head -1` could SIGPIPE under pipefail; plain `gh --version`.
- The empty-secret check named the env variable rather than the secret; env variables now carry the secrets' names.
- The store-credentials comment called it "the one" argument-borne secret; corrected (67cd0f7), and the spec too.

## Controller's mid-task change (bcbf701)

Done as asked: points 1–6 (early check with trap removal and search-list restore; ci.sh with nothing present; fresh
install right before the clean-tree check and release.sh; an `always()` removal straight after release.sh, before the
release and upload steps, plus a tolerant backstop; `-x … -T /usr/bin/codesign` instead of `-A` with the partition
list kept; the shared script). Tag checks unchanged. Docs and spec updated.

## Concerns

1. **`security import -P` passes the `.p12` password as an argument.** `security import` offers only `-P` or a GUI
   prompt (`security import -h`). The controller's command keeps `-P`, so I've stated it in the spec as a second
   exception beside `store-credentials`; the owner should know the spec's wording changed.
2. `-x` / `-T /usr/bin/codesign` is untested until the probe (probe item 3; fallback `-A`).
3. My additions beyond the brief: `persist-credentials: false`; the search list keeps the runner's keychains after
   ours (rather than replacing it), and is restored by `remove`.
4. The Developer ID intermediate on the runner (probe item 4).
5. Task 3's deferred minors (README.md:248's requirement wording, release.sh comments) untouched, as instructed.

---

# Fix report: polish round after review (74c42d1, 425b54c)

Commits:
- 74c42d1 Release workflow: say what the tag check guards against (an accidental tag, not a changed workflow) and offer a reviewer and a tag ruleset; the two dry-run fallbacks in the guide and the failure message; guarded removal; .swiftpm ignored
- 425b54c release.sh: a stalled archive on a runner points at the key's access list, not a prompt; the skip run's name and CI refusal in the header; the tree-change message covers fetching binaries; README states Apple's Developer ID requirement

What changed, by item:
1. Trust wording. `release.yml` header and the tag-check comment, `docs/releasing.md` setup e's intro, and the spec's
   "What the owner sets up once" item 4 now say: a `v*` tag on any commit satisfies the environment's rule and runs
   that commit's `release.yml`, so whoever can push tags (today the owner alone) can run a modified workflow with the
   secrets; the ancestry check stops only an accidental tag off `main`. Added to `docs/releasing.md` setup e a step 5,
   optional hardening: a required reviewer on `release` (every release and dry run waits for approval), and a tag
   ruleset on `v*` with Restrict creations/updates/deletions and the Repository admin role in its bypass list.
2. Probe fallbacks. (i) `docs/releasing.md` has a new "If a dry run fails" section under "A dry run": "0 valid
   identities" → missing Developer ID G2 intermediate, import `DeveloperIDG2CA.cer` (https://www.apple.com/certificateauthority/)
   in `signing-material.sh`'s `install` before the identity check; an archive that stalls or fails at code signing →
   replace `-T /usr/bin/codesign` with `-A` in its `security import`. (ii) `signing-material.sh` prints the
   `find-identity` output and its failure message points at the missing intermediate and that section. (iii)
   `release.sh`: new `ARCHIVE_STALLED_CI` used when `GITHUB_ACTIONS` is set ("the signing key's access list may be
   blocking codesign (docs/releasing.md, "If a dry run fails")"); the desk text is unchanged. No canned test pins
   either text (grep of test-release.sh), so none changed.
3. "Remove the signing material" now runs the script only if it exists, like the backstop.
4. `remove`'s final check captures the search list in a variable, then `grep -qxF <<<`.
5. `install_profile` records each destination path before `cp`.
6. PR body: edited to name the verified run at the head commit (below).
7. `.swiftpm/` added to `.gitignore`. Locally `git status --porcelain --ignored RestoreyCore/.swiftpm` printed
   nothing before the change: the folder holds only an empty `xcode/` directory, which git doesn't track. Now
   `git check-ignore -v` reports `.gitignore:15:.swiftpm/`.
8. (T3) `README.md`: the requirement is described as Apple's Developer ID requirement for team X72LEXP4DY: Apple's
   anchor, the intermediate marker `certificate 1[field.1.2.840.113635.100.6.2.6] exists`, the leaf marker
   `certificate leaf[field.1.2.840.113635.100.6.1.13] exists` and `certificate leaf[subject.OU] = "X72LEXP4DY"`, as
   in `scripts/verify-release-signing.sh`'s `TEAM_REQUIREMENT`.
9. (T3) `release.sh` header: the skip run's DMG is `Restorey-<version>-unnotarised.dmg` and the skip is refused when
   `CI` or `GITHUB_ACTIONS` is set. The "about four minutes" comment says "a clean build, takes several minutes".
10. (T3) `refuse_if_generation_changed_tree`: message "fetching binaries or generating the project changed the
    working tree: <names>", comment updated. No canned test quoted it; the plan's line (Task 3's refusals list) is
    updated; no other doc quoted it.
11. (T3) `docs/releasing.md` "Running it at a desk" item 5 rewrapped to 120 columns; no line in the file passes 120.

Nothing else in `release.sh` changed.

Covering checks:
- `actionlint -ignore 'label "xcode-27" is unknown' .github/workflows/release.yml`: clean.
- `shellcheck .github/scripts/signing-material.sh`: clean. `shellcheck scripts/release.sh`: the same three findings
  as before this round (SC2001 ×2, SC2010 at untouched lines; checked against the HEAD copy, which gives 3 too).
- `/bin/bash -n` on both scripts: ok. YAML parse of release.yml, ci.yml, action.yml: ok.
- `scripts/test-release.sh`: "test-release: OK".
- `scripts/ci.sh` locally (signed path, with Config/Local.xcconfig): exit 0, "All CI checks passed". Afterwards
  `git status --porcelain` showed only this round's edited files, nothing new.

CI at the new head 425b54c: **in progress at hand-back** (PR run https://github.com/jaydenk/restorey/actions/runs/46797050601). The PR body now names 67cd0f7 (run 46794018387, success) as the commit verified in CI, plus the local ci.sh run on this round's content.

Earlier runs: the d24013c and 67cd0f7 PR runs completed **success** (46793948472, 46794018387), as did 67cd0f7's push
run. bcbf701's runs were still in progress when 425b54c was pushed. The new head's runs started at once (not queued),
so I cancelled nothing.
