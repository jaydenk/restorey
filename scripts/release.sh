#!/usr/bin/env bash
# release.sh: build/release/Restorey-<version>.dmg, signed with Developer ID, notarised and stapled, from a clean commit.
# The workflow runs it on a tag (docs/releasing.md), and it runs the same way at a desk. The DMG's absolute path is the
# only thing on standard output; everything else goes to standard error.
#
# It takes no secret: the Developer ID identity is found in the keychain search list, the two profiles are installed
# files, and the notary service is reached through a notarytool keychain profile, never raw credentials.
#   NOTARY_PROFILE       the keychain profile's name (default restorey-notary)
#   NOTARY_KEYCHAIN      a keychain file holding it, passed to notarytool as --keychain (unset: the default keychains)
#   TAG_VERSION          when set (0.1.0 form), the run is refused unless it equals project.yml's MARKETING_VERSION
#                        and CHANGELOG.md's heading for it carries the release date (## [0.1.0] - 2026-12-02)
#   RELEASE_SKIP_NOTARY  1 skips the notary profile check, both submissions and both staples, and stops once the DMG
#                        is signed: for trying the build without uploading anything. Such a DMG is not a release, and
#                        is named Restorey-<version>-unnotarised.dmg. Refused when CI or GITHUB_ACTIONS is set.
#
# Also writes, in build/release: Restorey-<version>.dmg.sha256, notes.md (the version's CHANGELOG.md section and the
# SHA-256), notary-log-app.json and notary-log.json (the app's and the DMG's notary logs, each kept once its submission
# has an id), signing-report.txt (every check's output) and the archive, export and notary logs.
#
# The app is notarised and stapled first, then the DMG made from it (two submissions per release). Apple's
# syspolicy_check distribution fails an unstapled app inside a stapled DMG with "Notary Ticket Missing" (found in
# Task 3, 2 Dec 2026), and a stapled app passes Gatekeeper offline however it reaches a Mac. The app goes to the notary
# service as a zip (ditto -c -k --keepParent), which is only a carrier: it is deleted and is never an output.
#
# scripts/test-release.sh sources this file to try the notary verdict and the time limit with canned input, so
# everything below is functions until the last line.
set -euo pipefail

TEAM="X72LEXP4DY"
OUT="build/release"
ARCHIVE="$OUT/Restorey.xcarchive"
EXPORT="$OUT/export"
APP="$EXPORT/Restorey.app"
REPORT="$OUT/signing-report.txt"
DMG_IDENTIFIER="com.jaydenkerr.restorey.dmg"
# An archive, a clean build, takes several minutes. One that stalls on a keychain prompt and is answered late fails
# with "timestamps differ" anyway, so it is stopped instead.
ARCHIVE_LIMIT_SECONDS=1200
ARCHIVE_STALLED="the archive didn't finish in 20 minutes; a keychain prompt may be waiting (codesign wants to use the Developer ID key: choose Always Allow), then run again from the start"
# On a runner nobody can answer a prompt: the key's access list is what blocks codesign there.
ARCHIVE_STALLED_CI="the archive didn't finish in 20 minutes; the signing key's access list may be blocking codesign (docs/releasing.md, \"If a dry run fails\")"
# Gatekeeper's verdict on a notarised Developer ID item, from spctl.
NOTARISED_SOURCE="source=Notarized Developer ID"

step() { printf '\n==> %s\n' "$1"; }
# Messages go to standard error, also from inside a command substitution, which would otherwise swallow them.
die() { echo "error: $*" >&2; exit 1; }

# json_value <file> <key path>: a value from a JSON (or plist) file, or nothing when it is absent or unreadable.
json_value() { plutil -extract "$2" raw -o - - <"$1" 2>/dev/null || true; }
json_has() { plutil -extract "$2" json -o /dev/null - <"$1" 2>/dev/null; }

# ---- Refusals: each runs before anything is built ----

refuse_unless_clean() {
  local changes
  changes=$(git status --porcelain --untracked-files=normal)
  if [[ -n "$changes" ]]; then
    echo "error: the working tree has changes; a release is built from a commit"
    sed 's/^/  /' <<<"$changes"
    exit 1
  fi
}

# refuse_if_generation_changed_tree: fetching binaries and xcodegen must leave the tree as committed (vendor/ and the
# .xcodeproj are ignored). Runs after both, and lists untracked files too.
refuse_if_generation_changed_tree() {
  local changes
  changes=$(git status --porcelain --untracked-files=normal)
  if [[ -n "$changes" ]]; then
    echo "error: fetching binaries or generating the project changed the working tree: $(cut -c4- <<<"$changes" | paste -sd ' ' -)"
    exit 1
  fi
}

# Config/Base.xcconfig includes the git-ignored Config/Local.xcconfig, so whatever it sets would reach a release
# without being in the commit. It may hold only blank lines, // comments and one DEVELOPMENT_TEAM = <team>.
# local_config_is_team_only <file>: status 0 when the file is absent or holds only those.
local_config_is_team_only() {
  local file="$1" line teams=0
  [[ -f "$file" ]] || return 0
  while IFS= read -r line || [[ -n "$line" ]]; do
    if [[ "$line" =~ ^[[:space:]]*$ || "$line" =~ ^[[:space:]]*// ]]; then
      continue
    elif [[ "$line" =~ ^[[:space:]]*DEVELOPMENT_TEAM[[:space:]]*=[[:space:]]*${TEAM}[[:space:]]*$ ]]; then
      teams=$((teams + 1))
    else
      return 1
    fi
  done <"$file"
  (( teams <= 1 ))
}
refuse_unless_local_config_is_team_only() {
  local_config_is_team_only Config/Local.xcconfig \
    || die "Config/Local.xcconfig sets more than DEVELOPMENT_TEAM; a release takes its build settings from the commit. Move the other lines out and run again"
}

# ignored_config_files: the files under Config/ that git ignores, other than Config/Local.xcconfig, on one line.
ignored_config_files() {
  git ls-files --others --ignored --exclude-standard Config/ | grep -vxF Config/Local.xcconfig | paste -sd ' ' - || true
}
refuse_ignored_config_files() {
  local names
  names=$(ignored_config_files)
  [[ -z "$names" ]] || die "Config/ holds files git ignores ($names); a release takes its build settings from the commit"
}

refuse_skip_notary_in_ci() {
  if [[ -n "${CI:-}" || -n "${GITHUB_ACTIONS:-}" ]]; then die "RELEASE_SKIP_NOTARY is for a desk only"; fi
}

# marketing_version: project.yml's MARKETING_VERSION, which must be set once, in X.Y.Z form.
marketing_version() {
  local lines value
  lines=$(grep -E '^[[:space:]]*MARKETING_VERSION:' project.yml || true)
  [[ -n "$lines" && "$lines" != *$'\n'* ]] || die "project.yml must set MARKETING_VERSION exactly once"
  value=$(sed -E 's/^[[:space:]]*MARKETING_VERSION:[[:space:]]*"?([^"[:space:]]*)"?.*$/\1/' <<<"$lines")
  [[ "$value" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "project.yml's MARKETING_VERSION is '$value', not X.Y.Z"
  printf '%s\n' "$value"
}

refuse_unless_tag_matches() {
  local version="$1"
  if [[ -n "${TAG_VERSION:-}" && "$TAG_VERSION" != "$version" ]]; then
    die "the tag says $TAG_VERSION but project.yml's MARKETING_VERSION is $version"
  fi
}

# refuse_unless_changelog_dated <version> [changelog]: with TAG_VERSION set, the version's heading must carry the
# release date, a real one in YYYY-MM-DD form, as Keep a Changelog writes it, not "Unreleased": the tagged commit is
# the release. Without TAG_VERSION (a desk run, a dry run) it checks nothing. The section itself is
# changelog-section.sh's to check.
refuse_unless_changelog_dated() {
  local version="$1" file="${2:-CHANGELOG.md}" heading date
  [[ -n "${TAG_VERSION:-}" ]] || return 0
  heading=$(awk -v heading="## [$version]" 'index($0, heading) == 1 { print; exit }' "$file")
  if [[ "$heading" == *Unreleased* ]]; then
    die "$(basename "$file")'s heading for $version still says Unreleased; put the release date in it and tag that commit"
  fi
  date="${heading#"## [$version] - "}"
  # A real date: date(1) refuses month 13 and rolls 30 February over to March, so only a date it prints back unchanged
  # passes. /bin/date in UTC: neither PATH nor the local clock's daylight saving can change the answer.
  if [[ "$date" == "$heading" || ! "$date" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ \
      || "$(TZ=UTC /bin/date -j -f %Y-%m-%d "$date" +%Y-%m-%d 2>/dev/null || true)" != "$date" ]]; then
    die "$(basename "$file")'s heading for $version isn't dated YYYY-MM-DD ('$heading'); put the release date in it and tag that commit"
  fi
}

# `notarytool history` signs in with the profile and lists past submissions, so it fails without usable credentials.
refuse_unless_notary_profile() {
  local said
  if ! said=$(xcrun notarytool history "${notary_auth[@]}" 2>&1 >/dev/null); then
    echo "error: no notarytool keychain profile named $NOTARY_PROFILE; run: xcrun notarytool store-credentials $NOTARY_PROFILE --apple-id <Apple ID> --team-id $TEAM"
    [[ -z "$said" ]] || sed 's/^/  notarytool: /' <<<"$said"
    exit 1
  fi
}

# developer_id_identity: the SHA-1 of the first valid Developer ID Application identity for the team, so the DMG is
# signed by exactly that identity even when the search list holds others.
developer_id_identity() {
  local identities line
  identities=$(security find-identity -v -p codesigning 2>/dev/null || true)
  line=$(grep -E "\"Developer ID Application: .+ \\($TEAM\\)\"" <<<"$identities" | head -1 || true)
  [[ -n "$line" ]] || die "no Developer ID Application identity for $TEAM in the keychain search list"
  awk '{print $2}' <<<"$line"
}

# ---- Running a command with a time limit (bash only: macOS has no timeout(1)) ----

# tree_of <pid>: the process and all its descendants, one per line.
tree_of() {
  local child
  echo "$1"
  for child in $(pgrep -P "$1" 2>/dev/null || true); do tree_of "$child"; done
}

# kill_tree <pid>: stops a process and everything it started (xcodebuild runs codesign and others as children), so none
# is left behind holding a keychain prompt. Each round lists the tree again under every process known so far that is
# still alive (a child started in the gap is found under its living parent, and one whose parent has just died was
# already known) and signals all of them at once: TERM for up to 5 s, then KILL until none is left.
kill_tree() {
  local known="$1" alive pid round
  for round in 1 2 3 4 5 6 7 8 9 10; do
    alive=""
    for pid in $known; do
      if kill -0 "$pid" 2>/dev/null; then alive="$alive $(tree_of "$pid" | paste -sd ' ' -)"; fi
    done
    alive=$(tr ' ' '\n' <<<"$alive" | grep -v '^$' | sort -un | paste -sd ' ' - || true)
    [[ -n "$alive" ]] || return 0
    known=$(tr ' ' '\n' <<<"$known $alive" | grep -v '^$' | sort -un | paste -sd ' ' -)
    # shellcheck disable=SC2086
    if (( round <= 5 )); then kill -TERM $alive 2>/dev/null || true; else kill -KILL $alive 2>/dev/null || true; fi
    sleep 1
  done
}

# watchdog <pid> <seconds> <marker>: stops the process at the limit and leaves the marker file to say so.
watchdog() {
  local pid="$1" limit="$2" marker="$3" start=$SECONDS
  while kill -0 "$pid" 2>/dev/null; do
    if (( SECONDS - start >= limit )); then
      : >"$marker"
      kill_tree "$pid"
      return 0
    fi
    sleep 1
  done
}

RUNNING_PID=""
ZIP=""
# run_with_limit <seconds> <log> <command…>: runs the command with its output in the log. Its exit status, or 124
# when the limit stopped it.
run_with_limit() {
  local limit="$1" log="$2"; shift 2
  local marker watcher status=0
  marker=$(mktemp "${TMPDIR:-/tmp}/restorey-limit.XXXXXX")
  rm -f "$marker"
  "$@" >"$log" 2>&1 &
  RUNNING_PID=$!
  watchdog "$RUNNING_PID" "$limit" "$marker" &
  watcher=$!
  wait "$RUNNING_PID" 2>/dev/null || status=$?
  RUNNING_PID=""
  # When the watchdog fired, it is still stopping what's left of the tree: let it finish rather than cut it short.
  if [[ ! -e "$marker" ]]; then kill "$watcher" 2>/dev/null || true; fi
  wait "$watcher" 2>/dev/null || true
  if [[ -e "$marker" ]]; then
    rm -f "$marker"
    return 124
  fi
  return "$status"
}

# ---- Notarisation: the verdict is the JSON's status, never notarytool's exit status ----

# notary_issues <log.json>: the notary log's summary and one line per issue.
notary_issues() {
  local log="$1" i=0 summary
  summary=$(json_value "$log" statusSummary)
  [[ -z "$summary" ]] || echo "  notary log: $summary"
  if ! json_has "$log" issues.0; then
    echo "  (the notary log lists no issues)"
    return 0
  fi
  while json_has "$log" "issues.$i"; do
    echo "  $(json_value "$log" "issues.$i.severity"): $(json_value "$log" "issues.$i.path"): $(json_value "$log" "issues.$i.message")"
    i=$((i + 1))
  done
}

# notary_verdict <submit reply.json> <log.json, or "" when it couldn't be fetched> <notarytool's exit status>
# Passes only when the reply's status is Accepted and the log, which every release keeps, is there and agrees.
notary_verdict() {
  local reply="$1" log="$2" exit_status="$3" id status
  id=$(json_value "$reply" id)
  status=$(json_value "$reply" status)
  if [[ -z "$id" ]]; then
    if [[ -s "$reply" ]]; then
      echo "error: notarytool's reply has no submission id (exit $exit_status), so nothing was notarised; its reply:"
      sed 's/^/  /' "$reply"
    else
      echo "error: notarytool gave no reply and no submission id (exit $exit_status), so nothing was notarised; its messages, if any, are above"
    fi
    return 1
  fi
  if [[ "$status" != "Accepted" ]]; then
    echo "error: notarisation of submission $id ended with status '${status:-none}' (notarytool exit $exit_status)"
    if [[ -n "$log" && -s "$log" ]]; then notary_issues "$log"; else echo "  (no notary log could be fetched)"; fi
    return 1
  fi
  if [[ -z "$log" || ! -s "$log" ]]; then
    echo "error: submission $id was accepted, but its notary log couldn't be fetched, and a release keeps it; run again"
    return 1
  fi
  if [[ "$(json_value "$log" jobId)" != "$id" || "$(json_value "$log" status)" != "Accepted" ]]; then
    echo "error: the notary log isn't submission $id's Accepted log (jobId '$(json_value "$log" jobId)', status '$(json_value "$log" status)')"
    return 1
  fi
  echo "notarised: submission $id, status Accepted (notarytool exit $exit_status)"
  notary_issues "$log"
}

# notarise <file> <suffix>: submits the file and waits for the verdict. Its files in build/release carry the suffix
# ("-app" for the app's zip, "" for the DMG): notary-submit<suffix>.json (the reply), notary-log<suffix>.json (the
# log), and notarytool's own messages. Exits on any verdict but Accepted.
notarise() {
  local file="$1" suffix="$2" submit_status=0 id
  local reply="$OUT/notary-submit$suffix.json" log="$OUT/notary-log$suffix.json"
  local said="$OUT/notary-submit$suffix.log" fetch_said="$OUT/notary-log-fetch$suffix.log"
  # 25 minutes each: two waits must fit the workflow's 105-minute job beside the tests and the archive (release.yml).
  step "Notarise $(basename "$file"): uploads it to Apple's notary service and waits up to 25 minutes"
  xcrun notarytool submit "$file" "${notary_auth[@]}" --wait --timeout 25m -f json \
    >"$reply" 2>"$said" || submit_status=$?
  [[ ! -s "$said" ]] || sed 's/^/  notarytool: /' "$said"
  id=$(json_value "$reply" id)
  if [[ -n "$id" ]]; then
    # The log is fetched whatever the verdict. While a submission is still in progress there is none yet.
    if ! xcrun notarytool log "$id" "${notary_auth[@]}" "$log" >"$fetch_said" 2>&1; then
      sed 's/^/  notarytool log: /' "$fetch_said"
      rm -f "$log"
    fi
  fi
  local fetched_log=""
  if [[ -s "$log" ]]; then fetched_log="$log"; fi
  notary_verdict "$reply" "$fetched_log" "$submit_status" || exit 1
}

# ---- Checks ----

# validate_ticket <path> <what>: stapler validate, quietly into the report (-v prints about 100 lines of HTTP response);
# on failure it runs again with -v for the detail, then stops.
validate_ticket() {
  if ! report xcrun stapler validate "$1"; then
    xcrun stapler validate -v "$1" || true
    die "$2 has no valid stapled ticket ($1)"
  fi
}

# report <command…>: runs a check, its output both shown and added to the signing report; its status is the check's.
report() {
  { echo; echo "\$ $*"; } >>"$REPORT"
  "$@" 2>&1 | tee -a "$REPORT"
}

MOUNT=""
mount_dmg() {
  MOUNT=$(mktemp -d "${TMPDIR:-/tmp}/restorey-dmg.XXXXXX")
  # hdiutil also prints a deprecation notice for attach here; its errors matter more than the noise.
  hdiutil attach -quiet -nobrowse -readonly -mountpoint "$MOUNT" "$1" || die "couldn't mount $1 read-only"
}
detach_dmg() {
  if [[ -n "$MOUNT" ]]; then
    hdiutil detach -quiet "$MOUNT" 2>/dev/null || hdiutil detach -quiet -force "$MOUNT" 2>/dev/null || true
    rmdir "$MOUNT" 2>/dev/null || true
    MOUNT=""
  fi
}

# dmg_holds_app_and_link: the mounted DMG holds Restorey.app and an Applications link to /Applications, nothing else.
dmg_holds_app_and_link() {
  local listing
  listing=$(ls -A "$MOUNT" | grep -vE '^\.(fseventsd|Trashes|DS_Store)$' | paste -sd ' ' -)
  [[ "$listing" == "Applications Restorey.app" ]] || { echo "the DMG holds: $listing"; return 1; }
  [[ -L "$MOUNT/Applications" && "$(readlink "$MOUNT/Applications")" == "/Applications" ]] \
    || { echo "Applications isn't a link to /Applications"; return 1; }
  [[ -d "$MOUNT/Restorey.app" ]] || { echo "Restorey.app isn't an app bundle"; return 1; }
  echo "the DMG holds Restorey.app and an Applications link to /Applications"
}

# gatekeeper_accepts <spctl arguments…>: spctl must say accepted, with source=Notarized Developer ID.
gatekeeper_accepts() {
  local said
  said=$(spctl "$@" 2>&1 || true)
  echo "$said"
  grep -qE ': accepted$' <<<"$said" && grep -qxF "$NOTARISED_SOURCE" <<<"$said"
}

# syspolicy_passes <app>: syspolicy_check distribution, the checks macOS runs on an app at launch (Gatekeeper,
# XProtect, profiles, the stapled ticket), read from its JSON, because it never prints spctl's "accepted" or "source=".
# A pass is {"output": []}, or findings that are all Warnings; with --json its human-readable text goes to stderr.
syspolicy_passes() {
  local json status=0
  json=$(mktemp "${TMPDIR:-/tmp}/restorey-syspolicy.XXXXXX")
  syspolicy_check distribution "$1" --json >"$json" 2>/dev/null || true
  syspolicy_findings_pass "$json" || status=$?
  rm -f "$json"
  return "$status"
}

# syspolicy_findings_pass <json>: the verdict on syspolicy_check's JSON, separate so it can be tried on canned output.
# Any finding above Warning fails, "Notary Ticket Missing" included: the app is stapled.
syspolicy_findings_pass() {
  local json="$1" i=0 level blocking=0
  if ! json_has "$json" output; then
    echo "syspolicy_check gave no readable findings:"
    sed 's/^/  /' "$json"
    return 1
  fi
  while json_has "$json" "output.$i"; do
    level=$(json_value "$json" "output.$i.SyspolicyCheckErrorLevel")
    echo "syspolicy_check: $level: $(json_value "$json" "output.$i.SyspolicyCheckShortError"): $(json_value "$json" "output.$i.SyspolicyCheckLongError")"
    [[ "$level" == "Warning" ]] || blocking=$((blocking + 1))
    i=$((i + 1))
  done
  (( i > 0 )) || echo "syspolicy_check: no findings"
  (( blocking == 0 ))
}

# final_checks <dmg>: Gatekeeper's view of the stapled DMG and of the stapled app inside a read-only mount of it.
final_checks() {
  local dmg="$1"
  step "Final checks: Gatekeeper on the DMG and on the app inside it"
  report spctl_open "$dmg" || die "Gatekeeper doesn't accept $dmg as a notarised Developer ID disk image"
  mount_dmg "$dmg"
  report spctl_exec "$MOUNT/Restorey.app" || die "Gatekeeper doesn't accept the app in the DMG as notarised Developer ID"
  validate_ticket "$MOUNT/Restorey.app" "the app in the DMG"
  report syspolicy_passes "$MOUNT/Restorey.app" || die "syspolicy_check distribution found a problem with the app in the DMG"
  detach_dmg
}
spctl_open() { gatekeeper_accepts -a -t open -vvv --context context:primary-signature "$1"; }
spctl_exec() { gatekeeper_accepts -a -t exec -vvv "$1"; }

# ---- The release ----

cleanup() {
  if [[ -n "$RUNNING_PID" ]]; then kill_tree "$RUNNING_PID"; fi
  detach_dmg
  if [[ -n "$ZIP" ]]; then rm -f "$ZIP"; fi
}

# notarise_app: the exported app goes to the notary service as a zip, then its ticket is stapled to the app itself,
# and its signature is checked again (stapling adds the ticket to the bundle and must leave every signature valid).
notarise_app() {
  ZIP="$OUT/Restorey-app-for-notary.zip"
  step "Zip the app for the notary service"
  /usr/bin/ditto -c -k --keepParent "$APP" "$ZIP"
  notarise "$ZIP" "-app"
  rm -f "$ZIP"
  ZIP=""
  step "Staple the app"
  xcrun stapler staple "$APP"
  validate_ticket "$APP" "the stapled app"
  report scripts/verify-release-signing.sh "$APP" || die "verify-release-signing.sh failed on the stapled app"
}

main() {
  cd "$(dirname "${BASH_SOURCE[0]}")/.."
  exec 3>&1 1>&2
  trap cleanup EXIT
  trap 'echo "error: interrupted"; exit 130' INT TERM

  NOTARY_PROFILE="${NOTARY_PROFILE:-restorey-notary}"
  notary_auth=(--keychain-profile "$NOTARY_PROFILE")
  if [[ -n "${NOTARY_KEYCHAIN:-}" ]]; then notary_auth+=(--keychain "$NOTARY_KEYCHAIN"); fi
  local skip_notary=0
  [[ "${RELEASE_SKIP_NOTARY:-}" != 1 ]] || skip_notary=1

  if (( skip_notary == 1 )); then refuse_skip_notary_in_ci; fi
  refuse_unless_clean
  refuse_unless_local_config_is_team_only
  refuse_ignored_config_files
  local version notes identity build_number dmg
  version=$(marketing_version)
  refuse_unless_tag_matches "$version"
  notes=$(scripts/changelog-section.sh "$version")
  refuse_unless_changelog_dated "$version"
  if (( skip_notary == 0 )); then refuse_unless_notary_profile; fi
  identity=$(developer_id_identity)
  build_number=$(git rev-list --count HEAD)
  dmg="$OUT/Restorey-$version.dmg"
  # A skip run's DMG is never under the release name.
  if (( skip_notary == 1 )); then
    dmg="$OUT/Restorey-$version-unnotarised.dmg"
    echo "RELEASE_SKIP_NOTARY=1: nothing goes to Apple, and the DMG will be $dmg, which isn't a release"
  fi
  echo "Restorey $version (build $build_number) from $(git rev-parse --short HEAD)"

  rm -rf "$OUT"
  mkdir -p "$OUT"
  {
    echo "Restorey $version (build $build_number), commit $(git rev-parse HEAD)"
    echo "made $(date -u '+%Y-%m-%dT%H:%M:%SZ')"
  } >"$REPORT"

  step "Fetch vendored binaries (cached)"
  scripts/fetch-binaries.sh

  step "Generate the Xcode project"
  xcodegen generate --quiet
  refuse_if_generation_changed_tree

  # Its own derived data under build/release, emptied above, so every release is a clean build.
  step "Archive (Release, Developer ID, build $build_number, clean; several minutes)"
  local status=0
  run_with_limit "$ARCHIVE_LIMIT_SECONDS" "$OUT/archive.log" \
    xcodebuild -project Restorey.xcodeproj -scheme Restorey -configuration Release -archivePath "$ARCHIVE" \
      -derivedDataPath "$OUT/DerivedData" \
      CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="Developer ID Application" DEVELOPMENT_TEAM="$TEAM" \
      RESTOREY_APP_PROFILE="Restorey Developer ID" RESTOREY_AGENT_PROFILE="Restorey Agent Developer ID" \
      CURRENT_PROJECT_VERSION="$build_number" archive || status=$?
  if (( status == 124 )); then
    if [[ -n "${GITHUB_ACTIONS:-}" ]]; then die "$ARCHIVE_STALLED_CI"; fi
    die "$ARCHIVE_STALLED"
  elif (( status != 0 )); then
    tail -40 "$OUT/archive.log"
    die "the archive failed, full log in $OUT/archive.log"
  fi
  grep -E "ARCHIVE SUCCEEDED" "$OUT/archive.log" || die "xcodebuild exited 0 without ARCHIVE SUCCEEDED ($OUT/archive.log)"

  step "Export (Developer ID)"
  if ! xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportOptionsPlist Config/ExportOptions.plist \
      -exportPath "$EXPORT" >"$OUT/export.log" 2>&1; then
    tail -40 "$OUT/export.log"
    die "the export failed, full log in $OUT/export.log"
  fi
  grep -E "EXPORT SUCCEEDED" "$OUT/export.log" || die "xcodebuild exited 0 without EXPORT SUCCEEDED ($OUT/export.log)"

  # verify-bundle.sh also holds the Developer-window check ci.sh relies on: a Release app with any of its types fails.
  step "Check the exported app"
  report scripts/verify-bundle.sh "$APP" || die "verify-bundle.sh failed on $APP"
  report scripts/verify-release-signing.sh "$APP" || die "verify-release-signing.sh failed on $APP"
  report app_versions_are "$version" "$build_number" || die "the exported app's version isn't $version ($build_number)"

  if (( skip_notary == 0 )); then notarise_app; fi

  step "Make and sign $(basename "$dmg")"
  scripts/make-dmg.sh "$APP" "$dmg"
  codesign -s "$identity" --timestamp -i "$DMG_IDENTIFIER" "$dmg"
  report dmg_signature_is_ours "$dmg" || die "$dmg isn't signed as expected"
  mount_dmg "$dmg"
  report dmg_holds_app_and_link || die "$dmg doesn't hold what it should"
  detach_dmg

  if (( skip_notary == 1 )); then
    echo
    echo "warning: RELEASE_SKIP_NOTARY=1: stopped after signing $dmg. Neither it nor the app is notarised or stapled, so it isn't a release."
    return 0
  fi

  notarise "$dmg" ""

  step "Staple the DMG"
  xcrun stapler staple "$dmg"
  validate_ticket "$dmg" "the DMG"

  final_checks "$dmg"

  step "Checksum and notes"
  local sum
  (cd "$OUT" && shasum -a 256 "$(basename "$dmg")" >"$(basename "$dmg").sha256")
  sum=$(awk '{print $1}' "$dmg.sha256")
  printf '%s\n\nSHA-256 (%s): %s\n' "$notes" "$(basename "$dmg")" "$sum" >"$OUT/notes.md"
  cat "$dmg.sha256"
  echo "Restorey $version is ready: $dmg"
  echo "$PWD/$dmg" >&3
}

# app_versions_are <version> <build>: the exported app's CFBundleShortVersionString and CFBundleVersion.
app_versions_are() {
  local short build
  short=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist" 2>/dev/null || true)
  build=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$APP/Contents/Info.plist" 2>/dev/null || true)
  echo "CFBundleShortVersionString=$short CFBundleVersion=$build"
  [[ "$short" == "$1" && "$build" == "$2" ]]
}

# dmg_signature_is_ours <dmg>: signed by the team's Developer ID with a secure timestamp and the DMG identifier.
dmg_signature_is_ours() {
  local sig
  codesign --verify --strict "$1" || return 1
  sig=$(codesign -dvv "$1" 2>&1 || true)
  grep -E '^(Identifier|Authority|Timestamp|TeamIdentifier)=' <<<"$sig"
  grep -qxF "Identifier=$DMG_IDENTIFIER" <<<"$sig" \
    && grep -qE "^Authority=Developer ID Application: .+ \\($TEAM\\)$" <<<"$sig" \
    && grep -qxF "TeamIdentifier=$TEAM" <<<"$sig" \
    && grep -qE '^Timestamp=' <<<"$sig"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then main "$@"; fi
