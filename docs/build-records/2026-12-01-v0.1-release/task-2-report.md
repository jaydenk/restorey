# Task 2 report — BLOCKED at Step 4 (keychain prompt)

## Status

BLOCKED. Steps 1–3 and the ci.sh part of Step 5 are written (uncommitted). Step 4's `xcodebuild archive` hangs in
its first Developer ID `codesign` call (pid 71149, the `RestoreyCore_RestoreyCore.bundle` signature) with
`SecurityAgent` (pid 71150) running: the one-time "codesign wants to use the key … in your keychain" prompt is
waiting for the owner. Hung more than 13 minutes; no error text printed (codesign is blocked, not failing). Not
retried. Nothing committed.

Last log line (`build/release/archive.log`):

    /usr/bin/codesign --force --sign 866AD1DC067116BE233626B36A0AB38C6A0DC006 --requirements …
      --generate-entitlement-der --strip-disallowed-xattrs …/UninstalledProducts/macosx/RestoreyCore_RestoreyCore.bundle

Note: the archive got this far with the command-line `CODE_SIGN_STYLE=Manual` — the package target's resource
bundle was being signed with the Developer ID identity and no "does not support provisioning profiles" error had
appeared, so the fallback has not been needed so far.

What the owner needs to do: click **Always Allow** on the prompt (enter the login keychain password). If the
prompt has gone (the archive was killed), trigger it again with e.g.
`codesign -f -s "Developer ID Application: Jayden Kerr (X72LEXP4DY)" <a scratch copy of any binary>` and choose
Always Allow, then resume me to re-run Step 4, ci.sh, and commit.

## Changes so far (uncommitted)

- `scripts/verify-release-signing.sh` (new): for the app, the agent and restic — TeamIdentifier=X72LEXP4DY,
  `Authority=Developer ID Application:`, `flags=` with runtime, `Timestamp=` and no `Signed Time=`, no
  `get-task-allow`; app and agent `keychain-access-groups` exactly `["X72LEXP4DY.com.jaydenkerr.restorey"]` (via
  `plutil -extract … json`), `Contents/embedded.provisionprofile`; restic `Identifier=com.jaydenkerr.restorey.restic`;
  agent's Location entitlement; `codesign --verify --deep --strict`. One ok/FAIL line each, exit 1 after all,
  exit 2 on usage. The agent is taken as the single app in `Contents/Helpers` (with a check that it is
  `RestoreyAgent.app`), so a mis-named agent still has its signature checked. Bash 3.2-safe (tested with /bin/bash).
- `project.yml`: `PROVISIONING_PROFILE_SPECIFIER: $(RESTOREY_AGENT_PROFILE)` in RestoreyAgent's Release config
  (new `configs:` block) and `$(RESTOREY_APP_PROFILE)` in Restorey's; "Embed and sign restic" signs with
  `--timestamp` when `CONFIGURATION` is Release, `--timestamp=none` otherwise.
- `Config/Base.xcconfig`: `RESTOREY_APP_PROFILE =` and `RESTOREY_AGENT_PROFILE =`, with a comment naming release.sh.
- `Config/ExportOptions.plist` (new): developer-id, manual, X72LEXP4DY, "Developer ID Application", export, the two
  bundle IDs → "Restorey Developer ID" / "Restorey Agent Developer ID". `plutil -lint` OK.
- `scripts/ci.sh`: after the signed Debug verify-bundle, runs verify-release-signing.sh on the Debug app, fails if
  it exits 0, and also requires FAIL lines for the authority, the timestamp and get-task-allow (so an exit 1 for an
  unrelated reason doesn't count as the control). Not yet run in a full ci.sh.

## Positive control (Step 2): `scripts/verify-release-signing.sh build/DerivedData-signed/Build/Products/Debug/RestoreyDev.app`

    FAIL: the only app in Contents/Helpers is RestoreyAgent.app (found: RestoreyDevAgent.app)
    ok: RestoreyDev.app: TeamIdentifier=X72LEXP4DY
    FAIL: RestoreyDev.app: signed by a Developer ID Application certificate
    ok: RestoreyDev.app: hardened runtime (flags contain runtime)
    FAIL: RestoreyDev.app: secure timestamp (Timestamp= and no Signed Time=)
    FAIL: RestoreyDev.app: no get-task-allow entitlement
    FAIL: RestoreyDev.app: keychain-access-groups is exactly [X72LEXP4DY.com.jaydenkerr.restorey] (is: ["X72LEXP4DY.com.jaydenkerr.restorey.dev"])
    ok: RestoreyDev.app: Contents/embedded.provisionprofile exists
    ok: RestoreyDevAgent.app: TeamIdentifier=X72LEXP4DY
    FAIL: RestoreyDevAgent.app: signed by a Developer ID Application certificate
    ok: RestoreyDevAgent.app: hardened runtime (flags contain runtime)
    FAIL: RestoreyDevAgent.app: secure timestamp (Timestamp= and no Signed Time=)
    FAIL: RestoreyDevAgent.app: no get-task-allow entitlement
    FAIL: RestoreyDevAgent.app: keychain-access-groups is exactly [X72LEXP4DY.com.jaydenkerr.restorey] (is: ["X72LEXP4DY.com.jaydenkerr.restorey.dev"])
    ok: RestoreyDevAgent.app: Contents/embedded.provisionprofile exists
    ok: restic: TeamIdentifier=X72LEXP4DY
    FAIL: restic: signed by a Developer ID Application certificate
    ok: restic: hardened runtime (flags contain runtime)
    FAIL: restic: secure timestamp (Timestamp= and no Signed Time=)
    ok: restic: no get-task-allow entitlement
    FAIL: restic: Identifier=com.jaydenkerr.restorey.restic (is: com.jaydenkerr.restorey.dev.restic)
    ok: RestoreyDevAgent.app: has com.apple.security.personal-information.location
    ok: codesign --verify --deep --strict passes
    verify-release-signing: 12 check(s) failed: build/DerivedData-signed/Build/Products/Debug/RestoreyDev.app

Exit status 1 (same under /bin/bash 3.2). Also checked: the unsigned Release build fails 19 checks (exit 1); a
missing path prints `FAIL: … is not a directory` (exit 1); no argument prints usage (exit 2).

## Step 4 command (running, blocked)

    scripts/fetch-binaries.sh; xcodegen generate --quiet
    xcodebuild -project Restorey.xcodeproj -scheme Restorey -configuration Release \
      -archivePath build/release/Restorey.xcarchive \
      CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="Developer ID Application" DEVELOPMENT_TEAM=X72LEXP4DY \
      RESTOREY_APP_PROFILE="Restorey Developer ID" RESTOREY_AGENT_PROFILE="Restorey Agent Developer ID" archive \
      >build/release/archive.log 2>&1

Export, both checkers on the export, the before/after codesign comparison, ci.sh, README and commit: not done yet.

---

# Resumed after the keychain prompt (2 Dec 2026) — DONE

## What happened to the first archive

The owner answered the prompt about 17 hours later. The stalled codesign then failed with
`RestoreyCore_RestoreyCore.bundle: timestamps differ by 61829 seconds - check your system clock`: its signing time
was the moment it started, and the timestamp server's time was 17 hours on. Exit 65. The archive was run again from
scratch, and no prompt came up.

## Step 4, as run

    rm -rf build/release && mkdir -p build/release && xcodegen generate --quiet
    xcodebuild -project Restorey.xcodeproj -scheme Restorey -configuration Release \
      -archivePath build/release/Restorey.xcarchive \
      CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="Developer ID Application" DEVELOPMENT_TEAM=X72LEXP4DY \
      RESTOREY_APP_PROFILE="Restorey Developer ID" RESTOREY_AGENT_PROFILE="Restorey Agent Developer ID" archive
    # ** ARCHIVE SUCCEEDED **
    xcodebuild -exportArchive -archivePath build/release/Restorey.xcarchive \
      -exportOptionsPlist Config/ExportOptions.plist -exportPath build/release/export
    # ** EXPORT SUCCEEDED **

The command-line `CODE_SIGN_STYLE=Manual` worked. The package targets built and were signed without a profile
error, so the fallback was not needed.

## What the export did to each nested item

| Item | Archive (before) | Export (after) |
|---|---|---|
| Restorey.app | Identifier=com.jaydenkerr.restorey; Authority=Developer ID Application: Jayden Kerr (X72LEXP4DY); TeamIdentifier=X72LEXP4DY; flags=0x10000(runtime); Timestamp=2 Dec 2026 10:38:37 | same identifier, authority, team, flags; Timestamp=10:39:23 (re-signed); profile "Restorey Developer ID" |
| RestoreyAgent.app | Identifier=com.jaydenkerr.restorey.agent; Developer ID; X72LEXP4DY; runtime; Timestamp=10:36:08 | same; Timestamp=10:39:22 (re-signed); profile "Restorey Agent Developer ID"; entitlements unchanged (application-identifier, team-identifier, Location, keychain group X72LEXP4DY.com.jaydenkerr.restorey) |
| restic | Identifier=com.jaydenkerr.restorey.restic; Developer ID; X72LEXP4DY; runtime; Timestamp=10:38:32 (from the build script's new `--timestamp`) | Identifier=com.jaydenkerr.restorey.restic (kept); Developer ID; runtime; Timestamp=10:39:23 (re-signed) |

The export re-signed all three, and restic kept its identifier and got a timestamp. The archive already passes
verify-release-signing.sh (exit 0) before export, so a correct result doesn't rely on the export re-signing.
Neither the app nor the agent had `get-task-allow`, in the archive or in the export.

## Both checkers on the export

verify-release-signing.sh build/release/export/Restorey.app printed all 23 checks as `ok:`, ending in
`verify-release-signing: OK build/release/export/Restorey.app`. Exit 0.

verify-bundle.sh build/release/export/Restorey.app:

    build/release/export/Restorey.app: valid on disk
    build/release/export/Restorey.app: satisfies its Designated Requirement
    team: X72LEXP4DY
    verify-bundle: OK build/release/export/Restorey.app

Exit 0. verify-bundle.sh assumes nothing about development signing, so it needed no change.

Mutation check: in a copy of the export, re-signing only restic with Developer ID and `--timestamp=none` made exactly one
check fail: `FAIL: restic: secure timestamp …`, exit 1. `codesign --verify --deep --strict` still passed, because
nested code is sealed by its designated requirement and not by its hash. So the timestamp check is the only thing
that catches this.

## Step 5

- The install-dev.sh `xcodebuild` line alone (Debug, build/DerivedData-signed, -allowProvisioningUpdates) ended
  `** BUILD SUCCEEDED **` (build/install-dev.log). The Debug restic is still Apple Development with
  `Signed Time=` (no timestamp).
- `scripts/ci.sh`: exit 0. The new step prints the Debug app's 12 FAIL lines (authority, timestamp and
  get-task-allow included). Last lines:

      􁁛 Test run with 7 tests in 3 suites passed after 0.164 seconds.
      ==> All CI checks passed

## README

"Building from source" has a new paragraph about manual Developer ID signing for releases, the two profile
settings, ExportOptions.plist, restic's timestamp in Release, and what verify-release-signing.sh checks.

## Commit

89ec241 Release builds sign by hand with Developer ID profiles; a check of every signature in the bundle
(no Co-Authored-By line, no session link).

## Files changed

Config/Base.xcconfig, Config/ExportOptions.plist (new), project.yml, scripts/verify-release-signing.sh (new),
scripts/ci.sh, README.md.

## Self-review

- The `eval`-based checks were replaced with named helpers (`timestamped`, `verifies`).
- `plutil` key paths: the dots in the Location key are escaped (`com\.apple\…`). Unescaped dots would be read as a
  nested path, and the check would always fail.
- Empty-array expansion under `set -u` would break on bash 3.2, so the helper app list is a newline-separated
  string. Checked under /bin/bash.
- The ci.sh control asks for more than the brief's "fails if it exits 0": it also needs the three specific FAIL
  lines, so an exit 1 for an unrelated reason (a usage error, a missing path) can't pass as the control.
- `get-task-allow` is checked by grepping the entitlements XML. For unsigned code the XML is empty, so that check
  shows ok. The authority, team and timestamp checks fail on unsigned code anyway.

## Concerns

- A keychain prompt that is answered late makes codesign fail with "timestamps differ", not succeed. In CI the
  keychain is unlocked with a partition list, so this shouldn't happen there. release.sh (Task 3) may want a
  timeout around the archive.
- An Xcode archive and export now each contact Apple's timestamp server for every signature: about four minutes
  for the archive on this Mac.
