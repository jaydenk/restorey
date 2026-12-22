# Releasing Restorey

A tag named `vX.Y.Z` makes CI build Restorey, sign it with a Developer ID certificate, notarise it with Apple and
attach the resulting DMG to a draft GitHub Release. This page covers the one-off setup that lets CI do that, how to cut
a release, how to try the pipeline without releasing, how to run the same script on this Mac, and what to do when the
certificate expires or a key leaks.

Fixed values used throughout:

| Item | Value |
| --- | --- |
| Apple Developer team ID | `X72LEXP4DY` |
| App bundle ID | `com.jaydenkerr.restorey` |
| Agent bundle ID | `com.jaydenkerr.restorey.agent` |
| Profile names | `Restorey Developer ID` and `Restorey Agent Developer ID` |
| GitHub repository | `jaydenk/restorey` |
| GitHub environment | `release` |

Only the Account Holder of the Apple Developer team can create a Developer ID certificate.

## One-off setup

Do this once, in order. It produces a certificate, two provisioning profiles and a notary password, and puts them into
a GitHub environment that only `main` and release tags can read.

### a. The Developer ID Application certificate

1. On this Mac, open Keychain Access, then choose Keychain Access ▸ Certificate Assistant ▸ Request a Certificate
   from a Certificate Authority.
2. Enter your email address and a common name (for example `Restorey Developer ID`), leave the CA email blank, choose
   "Saved to disk" and save the request file. This also creates the private key in your login keychain, so do the
   rest of this step on the same Mac.
3. Sign in at developer.apple.com and go to Certificates, Identifiers & Profiles ▸ Certificates ▸ +.
4. Choose the Developer ID Application certificate type, using the G2 Sub-CA option, and continue.
5. Upload the request file from step 2, continue, then download the `.cer` file.
6. Open the `.cer` file (double-click it) so it is added to your login keychain.
7. Check that it paired with its private key by running `security find-identity -v -p codesigning`. A line like
   `Developer ID Application: … (X72LEXP4DY)` should be listed.
8. In Keychain Access, select the login keychain and the My Certificates category. Expand the Developer ID
   Application certificate so its private key shows underneath, select the certificate, and choose File ▸ Export
   Items. Save it as `DeveloperID.p12`, in the .p12 format.
9. When asked for a password, use a new random one: run `openssl rand -base64 24 | pbcopy`, which puts it on the
   clipboard without printing it, then paste it into Keychain Access's export dialog and into your password manager
   straight away. CI needs it later as `DEVELOPER_ID_P12_PASSWORD`.

### b. The App IDs

1. At developer.apple.com, go to Certificates, Identifiers & Profiles ▸ Identifiers.
2. Look for `com.jaydenkerr.restorey` and `com.jaydenkerr.restorey.agent`. For each one that is missing, choose +
   and register a new macOS App ID, with an explicit bundle ID exactly as above.
3. Tick no capabilities on either one. Restorey's Keychain sharing needs none, and Location is a hardened-runtime
   entitlement, not an App ID capability.

### c. The two provisioning profiles

1. Go to Certificates, Identifiers & Profiles ▸ Profiles ▸ +.
2. Choose the Developer ID distribution type for macOS, and continue.
3. Select the App ID `com.jaydenkerr.restorey`, continue, and select the Developer ID Application certificate from
   (a). Name the profile exactly `Restorey Developer ID`, then generate and download it.
4. Repeat for the App ID `com.jaydenkerr.restorey.agent`, naming the profile exactly `Restorey Agent Developer ID`.
5. Copy both downloaded `.provisionprofile` files into
   `~/Library/Developer/Xcode/UserData/Provisioning Profiles/`, so the release script finds them when it runs on this
   Mac. Create the folder if it does not exist.
6. Check a profile's name with
   `security cms -D -i "<profile>.provisionprofile" | plutil -extract Name raw -o - -`. The name must match
   exactly, because the build looks the profiles up by name.

### d. The notary password

`notarytool` signs in to Apple's notary service with your Apple ID and an app-specific password, which is a separate
password that can do nothing but this and can be revoked on its own.

1. Sign in at https://account.apple.com and go to Sign-In and Security ▸ App-Specific Passwords.
2. Choose + and name the password `restorey-notary`. Apple shows it once, in the form `xxxx-xxxx-xxxx-xxxx`.
3. Copy it into your password manager straight away. Don't paste it into a terminal command line, a chat or a
   document. Apple can't show it again, but you can make a new one at any time.
4. Store it for this Mac, so the script can notarise here. Run this, with the Apple ID's email address in place of
   `<Apple ID email>`:

   ```sh
   xcrun notarytool store-credentials restorey-notary --apple-id <Apple ID email> --team-id X72LEXP4DY
   ```

   It asks for the app-specific password at a secure prompt, where nothing you type or paste is shown. It checks the
   password with Apple and, only if Apple accepts it, stores it in your login keychain under the profile name
   `restorey-notary`. If Apple refuses it, check the Apple ID and the password and run the command again.

### e. The GitHub environment and secrets

The environment is what stops a workflow on any other branch, or in a pull request, from reading the signing
material. It doesn't stop a `v*` tag on any commit: that tag satisfies the environment's rule and runs that commit's
copy of `release.yml`, which the workflow's own "the tag is on `main`" check can't guard against if the file was
changed. So anyone who can push tags can use the signing material; today that is the owner alone. The workflow's check
catches a tag put on the wrong commit by mistake.

1. On GitHub, open `jaydenk/restorey` and go to Settings ▸ Environments ▸ New environment. Name it `release`.
2. In the environment, under Deployment branches and tags, choose the selected branches and tags option, then add a
   branch rule `main` and a tag rule `v*`. `main` is allowed because a manually started run (a dry run) runs from a
   branch.
3. Add these seven environment secrets, one at a time. For the three files, put the file's base64 on the clipboard
   with `base64 -i <file> | pbcopy`, then paste it into the secret's value. For the notary password, copy it from
   your password manager. Don't paste any secret into a terminal command line, a chat or a document.

   | Secret | Value |
   | --- | --- |
   | `DEVELOPER_ID_P12_BASE64` | `base64 -i DeveloperID.p12` |
   | `DEVELOPER_ID_P12_PASSWORD` | The password chosen in (a), step 9 |
   | `PROFILE_APP_BASE64` | `base64 -i` of the `Restorey Developer ID` profile |
   | `PROFILE_AGENT_BASE64` | `base64 -i` of the `Restorey Agent Developer ID` profile |
   | `NOTARY_APPLE_ID` | The Apple ID's email address, from (d) |
   | `NOTARY_PASSWORD` | The app-specific password from (d) |
   | `NOTARY_TEAM_ID` | `X72LEXP4DY` |

4. Check the list under the environment's secrets shows all seven names.
5. Optional hardening, your choice:
   - Add yourself as a required reviewer on the `release` environment (Settings ▸ Environments ▸ `release` ▸
     Required reviewers). Every release and every dry run then waits for your approval before it can read the
     secrets.
   - Add a tag ruleset (Settings ▸ Rules ▸ Rulesets ▸ New ruleset ▸ New tag ruleset) targeting tags matching
     `v*`, with Restrict creations, Restrict updates and Restrict deletions turned on and the Repository admin
     role in its bypass list, so no one else with write access can push or move a release tag.

### f. Clean up

1. Delete `DeveloperID.p12` from Downloads and anywhere else you saved it, and empty the Trash. The certificate and
   its private key stay in your login keychain, which is what local runs use.
2. Keep the `.p12` password and the app-specific password in your password manager, so a lost secret can be replaced
   without issuing a new certificate. Apple can't show an app-specific password again, but a new one can be made at
   any time.
3. Run `security find-identity -v -p codesigning` and confirm the Developer ID identity is still listed, and check
   both profiles are in `~/Library/Developer/Xcode/UserData/Provisioning Profiles/`.

## Cutting a release

1. Set `MARKETING_VERSION` in `project.yml` to the new version (for example `0.1.0`).
2. Add a section for that version to `CHANGELOG.md`. The release notes are taken from it, and the release script
   refuses a tag with no section, an empty one, or one with sub-headings and nothing under them.
3. In the commit that will be tagged, replace `Unreleased` in that version's heading with the release date, from
   `date +%F` (for example `## [0.1.0] - 2026-12-02`). On a tag the release script refuses a heading that still says
   `Unreleased` or whose date isn't in `YYYY-MM-DD` form.
4. Merge these changes to `main` through a pull request.
5. From an up-to-date `main`, tag and push:

   ```sh
   git tag vX.Y.Z
   git push origin vX.Y.Z
   ```

   The tag must match `MARKETING_VERSION` and must be on `main`. The workflow refuses it otherwise.
6. Watch the Release workflow in the repository's Actions tab. It first checks that the signing secrets work (a wrong
   password fails the run in its first minutes, and the check removes everything it installed), runs the tests,
   installs the signing material afresh, builds, signs, notarises and staples the DMG, removes the signing material,
   then creates a **draft** pre-release with the DMG, its `.sha256` file and the changelog section. Each of the two
   notarisation waits (the app's, then the DMG's) is limited to 25 minutes, so both fit the job's 105-minute limit;
   they usually take a few minutes. If one runs out, the job fails, and re-running the job submits again.
7. Before starting the checklist, open the draft's page in a private browser window (signed out of GitHub) and check
   that neither the draft nor its assets can be seen.
8. Work through [docs/release-checklist.md](release-checklist.md) on the draft's DMG, then publish the draft as a
   pre-release, or note why not. If the draft fails the checklist, delete the draft and its tag
   (`git push origin :refs/tags/vX.Y.Z`), fix the problem and tag again.

## A dry run

A dry run does everything a release does except create the GitHub Release. Use it to try the pipeline before the first
tag, or after changing the workflow or the script.

1. On GitHub, go to Actions ▸ Release ▸ Run workflow, choose the `main` branch and run it.
2. When it finishes, open the run. It keeps the logs, the SHA-256 checksum and the signing report for 7 days, in the
   `release-logs` artefact: the release's own files are in its `release` folder, beside the test and build logs. A
   good dry run is green, creates no release (`gh release list` shows none new), and its `signing-report.txt` contains exactly two `source=Notarized Developer ID` lines (the DMG, then the app inside it),
   followed by the staple validation of the mounted app (`The validate action worked!`) and
   `syspolicy_check: no findings`.
3. It never keeps the DMG. The repository is public, and any signed-in GitHub user can download a workflow artefact,
   which would put a notarised DMG out before it passed its checklist.

A dry run can only run from `main`, because the `release` environment admits only `main` and `v*` tags.

### If a dry run fails

The step that failed and its message say where to look. The first two failures are expected possibilities on a new
runner, each with a known fix in `.github/scripts/signing-material.sh`; the next two are the runner's, not the
build's, and the last can be either:

- **"Check the signing credentials" reports 0 valid identities.** The runner lacks Apple's Developer ID G2
  intermediate certificate, so the imported certificate doesn't chain to a trusted root. Download `DeveloperIDG2CA.cer`
  from https://www.apple.com/certificateauthority/ into the repository and import it into the keychain in
  `signing-material.sh`'s `install`, before the identity check.
- **The archive stalls until the 20-minute limit, or fails at code signing.** The key's access list is blocking the
  `codesign` that `xcodebuild` runs. In `signing-material.sh`'s `security import`, replace `-T /usr/bin/codesign`
  with `-A`.
- **The final Gatekeeper check fails, with `spctl` printing `override=security disabled` instead of a `source=`
  line.** Gatekeeper's assessments are turned off on the runner's image, so `spctl` reports that rather than a
  verdict. That is the runner's setting, not the build: both notary verdicts (Accepted, in `notary-log-app.json` and
  `notary-log.json`) and both staple validations (the app's and the DMG's) have passed by then, and they are what a
  Mac checks. The fix is to make the `spctl` check in `release.sh` tolerate that one state on a runner only, as a
  deliberate follow-up change through a pull request with its own test, not an ad hoc edit to get a run through.
- **The DMG can't be attached on the runner** ("couldn't mount … read-only"). Disk images have failed on this runner
  before (the note in `.github/workflows/ci.yml` about the disk image that vanished mid-test). Run the job again.
- **The CI checks stop with "CI checks still running after 38 minutes, in step …".** A test or a build hung, and the
  watchdog in `scripts/ci.sh` stopped it (exit status 124; README, "Building from source"). The message names the step,
  and the `hang` folder in the `release-logs` artefact says where in it.

Change it through a pull request, as for any change to the pipeline, then run the dry run again.

### What a dry run cannot prove

A dry run runs from `main`, never from a tag, so these first run for real on the first tag:

- the workflow's check that the tag is `vX.Y.Z` and on `main`'s history (`.github/scripts/check-release-ref.sh`,
  which `scripts/test-release.sh` tries against a throwaway repository);
- `TAG_VERSION` matching `MARKETING_VERSION`, and the changelog heading's date (both tried on canned input by
  `scripts/test-release.sh`);
- `gh release create --draft --verify-tag`;
- that the draft's assets can't be seen by someone signed out: check in a private browser window before starting the
  checklist (Cutting a release, step 7).

## Running it at a desk

`scripts/release.sh` is the script the workflow runs, and it works on this Mac too. It finds the Developer ID
identity in your keychain and the profiles in `~/Library/Developer/Xcode/UserData/Provisioning Profiles/`, and signs in
to the notary service through the `restorey-notary` keychain profile that setup (d), step 4, stored in your login
keychain. It needs no exported variables and takes no secret as an argument.

1. In the repository, with a clean working tree, run it. `Config/Local.xcconfig` is git-ignored but feeds the build,
   so the script refuses to run if it holds anything but blank lines, `//` comments and one
   `DEVELOPMENT_TEAM = X72LEXP4DY`, or if `Config/` holds any other file git ignores: a release takes its build
   settings from the commit.

   ```sh
   scripts/release.sh
   ```

2. To use a different keychain profile or keychain, set `NOTARY_PROFILE` (default `restorey-notary`) or
   `NOTARY_KEYCHAIN` (the path of a keychain file; unset means your default keychains) first. The workflow uses
   `NOTARY_KEYCHAIN` for its temporary keychain. A desk run doesn't need either.
3. Optionally set `TAG_VERSION` (for example `TAG_VERSION=0.1.0`). The script then refuses to run unless it equals
   `MARKETING_VERSION` and `CHANGELOG.md`'s heading for it carries the release date (`## [0.1.0] - 2026-12-02`, not
   `Unreleased`). The workflow sets it from the tag.
4. The script writes `build/release/Restorey-<version>.dmg`, signed, notarised and stapled, with its `.sha256` file
   beside it, and prints the DMG's path. It notarises twice, waiting up to 25 minutes for each: first the app (sent
   as a zip, which is deleted afterwards), whose ticket is stapled to the app before the DMG is made from it, then
   the DMG. Beside the DMG are
   `notes.md` (the version's changelog section and the SHA-256), `notary-log-app.json` and `notary-log.json` (Apple's
   logs of the app's and the DMG's submissions, kept whatever the verdict) and `signing-report.txt` (the output of
   every signature and Gatekeeper check). It stops with a message at the first check that fails.
5. Every release is a clean build, with its own derived data under `build/release`, so it takes longer than an
   incremental build: several minutes, most of it signing each item with a secure timestamp. If the archive hasn't
   finished after 20 minutes, the script stops: a keychain prompt may be waiting for you to let `codesign` use the
   Developer ID key. Choose Always Allow, then run the script again from the start (a signature answered that late
   fails anyway).
6. To try the build without uploading anything to Apple, set `RELEASE_SKIP_NOTARY=1`. The script then skips the
   notary profile check, sends nothing to Apple, staples nothing, and stops once the DMG is signed. That DMG is named
   `Restorey-<version>-unnotarised.dmg`, never the release name, because it isn't a release. The script refuses
   `RELEASE_SKIP_NOTARY=1` when `CI` or `GITHUB_ACTIONS` is set: it is for a desk only.

## Renewing

The Developer ID Application certificate lasts five years, and the provisioning profiles expire with it. Renewing
doesn't change the app's designated requirement, so the Full Disk Access grant and the Keychain items survive the
change.

1. Before the certificate expires, repeat setup (a) to issue a new certificate and a new `.p12`.
2. Repeat (c) to generate both profiles again against the new certificate, using the same names, and replace the
   copies in `~/Library/Developer/Xcode/UserData/Provisioning Profiles/`.
3. Replace the secrets `DEVELOPER_ID_P12_BASE64`, `DEVELOPER_ID_P12_PASSWORD`, `PROFILE_APP_BASE64` and
   `PROFILE_AGENT_BASE64` in the `release` environment, then do (f) again.
4. Run a dry run to prove the new certificate and profiles work before the next tag.

## If a key leaks

Act on the part that leaked, then replace its secrets. Don't wait to find out whether it was used.

- **The certificate or its `.p12` (or the `.p12` password together with the file):** at developer.apple.com, go to
  Certificates ▸ the Developer ID Application certificate ▸ Revoke. Then do the whole of setup (a), (c), (e) and (f)
  again, and run a dry run.
- **The notary app-specific password (or it has stopped working):** at https://account.apple.com, go to Sign-In and
  Security ▸ App-Specific Passwords and revoke `restorey-notary`. Then create a new one as in (d), replace
  `NOTARY_PASSWORD` in the environment, run the `store-credentials` command from (d), step 4, again on this Mac, and
  run a dry run. Changing the Apple ID's main password revokes every app-specific password, so the same steps apply
  after that.
- **A provisioning profile:** a profile on its own can't sign anything. Regenerate it as in (c) and replace its secret
  if you want it out of circulation.

After a revocation, check the repository's Actions history for runs you don't recognise.
