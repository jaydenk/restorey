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

Do this once, in order. It produces a certificate, two provisioning profiles and a notary API key, and puts them into a
GitHub environment that only `main` and release tags can read.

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

### d. The notary API key

1. Sign in to App Store Connect and go to Users and Access ▸ Integrations ▸ Team Keys. (Use a Team key, not an
   individual key.)
2. Generate a new key named `restorey-notary` with the **Developer** role.
3. Download the `.p8` file. Apple lets you download it once only, so save it somewhere safe straight away.
4. Note the Key ID shown against the key and the Issuer ID shown at the top of the page. Neither is secret on its own,
   but they are stored as secrets with the key.
5. If `notarytool` later refuses the key with a 401 or 403 error, the role is too narrow. Generate a second key with
   the **App Manager** role, use that instead, and revoke the first one.

### e. The GitHub environment and secrets

The environment is what stops a workflow on any other branch, or in a pull request, from reading the signing
material.

1. On GitHub, open `jaydenk/restorey` and go to Settings ▸ Environments ▸ New environment. Name it `release`.
2. In the environment, under Deployment branches and tags, choose the selected branches and tags option, then add a
   branch rule `main` and a tag rule `v*`. `main` is allowed because a manually started run (a dry run) runs from a
   branch.
3. Add these seven environment secrets, one at a time. For the three files, put the file's base64 on the clipboard
   with `base64 -i <file> | pbcopy`, then paste it into the secret's value. Don't paste any secret into a terminal
   command line, a chat or a document.

   | Secret | Value |
   | --- | --- |
   | `DEVELOPER_ID_P12_BASE64` | `base64 -i DeveloperID.p12` |
   | `DEVELOPER_ID_P12_PASSWORD` | The password chosen in (a), step 9 |
   | `PROFILE_APP_BASE64` | `base64 -i` of the `Restorey Developer ID` profile |
   | `PROFILE_AGENT_BASE64` | `base64 -i` of the `Restorey Agent Developer ID` profile |
   | `NOTARY_KEY_P8_BASE64` | `base64 -i` of the `.p8` file |
   | `NOTARY_KEY_ID` | The Key ID from (d) |
   | `NOTARY_ISSUER_ID` | The Issuer ID from (d) |

4. Check the list under the environment's secrets shows all seven names.

### f. Clean up

1. Delete `DeveloperID.p12` and the `.p8` file from Downloads and anywhere else you saved them, and empty the Trash.
   The certificate and its private key stay in your login keychain, which is what local runs use.
2. Keep the `.p12` password and the `.p8` file (or an encrypted copy of it) in your password manager, so a lost
   secret can be replaced without issuing a new certificate or key. Apple will not show the `.p8` again.
3. Run `security find-identity -v -p codesigning` and confirm the Developer ID identity is still listed, and check
   both profiles are in `~/Library/Developer/Xcode/UserData/Provisioning Profiles/`.

## Cutting a release

1. Set `MARKETING_VERSION` in `project.yml` to the new version (for example `0.1.0`).
2. Add a section for that version to `CHANGELOG.md`. The release notes are taken from it, and the release script
   refuses a tag with no section.
3. Merge both changes to `main` through a pull request.
4. From an up-to-date `main`, tag and push:

   ```sh
   git tag vX.Y.Z
   git push origin vX.Y.Z
   ```

   The tag must match `MARKETING_VERSION` and must be on `main`. The workflow refuses it otherwise.
5. Watch the Release workflow in the repository's Actions tab. It runs the tests, builds, signs, notarises and staples
   the DMG, then creates a **draft** pre-release with the DMG, its `.sha256` file and the changelog section. A
   notarisation wait can take a while. If it runs out, the job fails, and re-running the job submits again.
6. Work through [docs/release-checklist.md](release-checklist.md) on the draft's DMG, then publish the draft as a
   pre-release, or note why not. If the draft fails the checklist, delete the draft and its tag
   (`git push origin :refs/tags/vX.Y.Z`), fix the problem and tag again.

## A dry run

A dry run does everything a release does except create the GitHub Release. Use it to try the pipeline before the first
tag, or after changing the workflow or the script.

1. On GitHub, go to Actions ▸ Release ▸ Run workflow, choose the `main` branch and run it.
2. When it finishes, open the run. It keeps the logs, the SHA-256 checksum and the signing report for 7 days.
3. It never keeps the DMG. The repository is public, and any signed-in GitHub user can download a workflow artefact,
   which would put a notarised DMG out before it passed its checklist.

A dry run can only run from `main`, because the `release` environment admits only `main` and `v*` tags.

## Running it at a desk

`scripts/release.sh` is the script the workflow runs, and it works on this Mac too. It finds the Developer ID
identity in your keychain and the profiles in `~/Library/Developer/Xcode/UserData/Provisioning Profiles/`, and reads
the notary key from three environment variables.

1. Have the `.p8` file somewhere on this Mac. Use the copy from your password manager and delete it afterwards.
2. In the repository, with a clean working tree, set the variables in your shell. The script
   takes no secret as an argument:

   ```sh
   export NOTARY_KEY_PATH=/path/to/AuthKey_XXXXXXXXXX.p8
   export NOTARY_KEY_ID=XXXXXXXXXX
   export NOTARY_ISSUER_ID=xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx
   scripts/release.sh
   ```

3. Optionally set `TAG_VERSION` (for example `TAG_VERSION=0.1.0`). The script then refuses to run unless it equals
   `MARKETING_VERSION`. The workflow sets it from the tag.
4. The script writes `build/release/Restorey-<version>.dmg`, signed, notarised and stapled, with its `.sha256` file
   beside it. It stops with a message at the first check that fails.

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
- **The notary API key (the `.p8` file):** in App Store Connect, go to Users and Access ▸ Integrations ▸ Team Keys
  and revoke `restorey-notary`. Then repeat (d), replace `NOTARY_KEY_P8_BASE64`, `NOTARY_KEY_ID` and
  `NOTARY_ISSUER_ID` in the environment, and run a dry run.
- **A provisioning profile:** a profile on its own can't sign anything. Regenerate it as in (c) and replace its secret
  if you want it out of circulation.

After a revocation, check the repository's Actions history for runs you don't recognise.
