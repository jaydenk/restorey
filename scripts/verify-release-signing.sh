#!/usr/bin/env bash
# verify-release-signing.sh <Restorey.app>
# Checks every signature in a Developer ID release bundle: the app, its agent (Contents/Helpers/RestoreyAgent.app)
# and restic (Contents/Helpers/restic). Prints one "ok:" or "FAIL:" line per check and exits 1 after printing every
# failure, so one run shows everything that is wrong. verify-bundle.sh covers the layout and identifiers; this
# covers what only a release signature has: the Developer ID authority, a secure timestamp and no get-task-allow,
# with codesign's own check that each item meets Apple's Developer ID requirement for this team (Apple's anchor, the
# Developer ID intermediate and leaf, and leaf[subject.OU] = X72LEXP4DY).
# ci.sh runs it on the development-signed Debug app and requires it to fail (the positive control).
set -euo pipefail

TEAM="X72LEXP4DY"
ROOT_ID="com.jaydenkerr.restorey"
KEYCHAIN_GROUP="$TEAM.$ROOT_ID"
RESTIC_ID="$ROOT_ID.restic"
AGENT_NAME="RestoreyAgent.app"

[[ $# -eq 1 && "$1" != -* ]] || { echo "usage: verify-release-signing.sh <Restorey.app>" >&2; exit 2; }
APP="${1%/}"
[[ -d "$APP" ]] || { echo "FAIL: $APP is not a directory"; exit 1; }

failures=0
check() { # check <description> <command…>: one ok/FAIL line, and a failure is counted, not fatal.
  local what="$1"; shift
  if "$@"; then echo "ok: $what"; else echo "FAIL: $what"; failures=$((failures + 1)); fi
}
has_line() { grep -qE "$2" <<<"$1"; }
lacks_line() { ! grep -qE "$2" <<<"$1"; }
equals() { [[ "$1" == "$2" ]]; }
# A secure timestamp shows as Timestamp=; a signature without one shows the signer's clock as Signed Time=.
timestamped() { has_line "$1" "^Timestamp=" && lacks_line "$1" "^Signed Time="; }
verifies() { codesign --verify --deep --strict "$1" 2>/dev/null; }
# Entitlements can only be read from signed code: with no CodeDirectory there is nothing to read, and an empty reading
# must not pass as "no get-task-allow".
no_get_task_allow() { has_line "$1" "^CodeDirectory " && lacks_line "$2" "get-task-allow"; }
# The team's own Developer ID certificate, chained to Apple, checked by codesign itself rather than read from its report.
# Apple's Developer ID form: Apple's anchor, the Developer ID intermediate (6.2.6), a Developer ID Application leaf
# (6.1.13) and the team as the leaf's OU; a Developer ID build's designated requirement has the same clause.
TEAM_REQUIREMENT="anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = \"$TEAM\""
meets_team_requirement() { codesign --verify --test-requirement="=$TEAM_REQUIREMENT" "$1" 2>/dev/null; }

# The agent is looked for as whatever app sits in Contents/Helpers, so a bundle with the wrong agent name still has
# its agent's signature checked (a Debug build's RestoreyDevAgent.app, in the positive control).
RESTIC="$APP/Contents/Helpers/restic"
AGENT="$APP/Contents/Helpers/$AGENT_NAME"
helper_apps=$(find "$APP/Contents/Helpers" -maxdepth 1 -name '*.app' -type d 2>/dev/null || true)
check "the only app in Contents/Helpers is $AGENT_NAME (found: $(sed 's|.*/||' <<<"$helper_apps" | paste -sd ' ' -))" \
  equals "$helper_apps" "$AGENT"
if [[ -n "$helper_apps" && "$helper_apps" != *$'\n'* ]]; then AGENT="$helper_apps"; fi

# `codesign -dvv` reports on stderr, and fails on unsigned or missing code: keep whatever it printed.
signature() { codesign -dvv "$1" 2>&1 || true; }
entitlements() { codesign -d --entitlements - --xml "$1" 2>/dev/null || true; }
# A plist array from the entitlements, as JSON (e.g. ["X.a"]); empty when the key is absent.
ent_json() { plutil -extract "$2" json -o - - <<<"$1" 2>/dev/null || true; }
ent_raw() { plutil -extract "$2" raw -o - - <<<"$1" 2>/dev/null || true; }

for part in "$APP" "$AGENT" "$RESTIC"; do
  name=$(basename "$part")
  sig=$(signature "$part")
  ent=$(entitlements "$part")
  check "$name: TeamIdentifier=$TEAM" has_line "$sig" "^TeamIdentifier=$TEAM\$"
  check "$name: signed by a Developer ID Application certificate" has_line "$sig" "^Authority=Developer ID Application: "
  check "$name: hardened runtime (flags contain runtime)" has_line "$sig" "^CodeDirectory .*flags=0x[0-9a-f]+\([^)]*runtime"
  check "$name: secure timestamp (Timestamp= and no Signed Time=)" timestamped "$sig"
  check "$name: no get-task-allow entitlement (and the signature has a CodeDirectory to read it from)" \
    no_get_task_allow "$sig" "$ent"
  check "$name: satisfies $TEAM_REQUIREMENT" meets_team_requirement "$part"
  if [[ "$part" != "$RESTIC" ]]; then
    check "$name: keychain-access-groups is exactly [$KEYCHAIN_GROUP] (is: $(ent_json "$ent" keychain-access-groups))" \
      equals "$(ent_json "$ent" keychain-access-groups)" "[\"$KEYCHAIN_GROUP\"]"
    check "$name: Contents/embedded.provisionprofile exists" test -f "$part/Contents/embedded.provisionprofile"
  fi
done

restic_id=$(awk -F= '/^Identifier=/{print $2}' <<<"$(signature "$RESTIC")")
check "restic: Identifier=$RESTIC_ID (is: $restic_id)" equals "$restic_id" "$RESTIC_ID"
check "$(basename "$AGENT"): has com.apple.security.personal-information.location" \
  equals "$(ent_raw "$(entitlements "$AGENT")" 'com\.apple\.security\.personal-information\.location')" "true"
check "codesign --verify --deep --strict passes" verifies "$APP"

if (( failures > 0 )); then
  echo "verify-release-signing: $failures check(s) failed: $APP"
  exit 1
fi
echo "verify-release-signing: OK $APP"
