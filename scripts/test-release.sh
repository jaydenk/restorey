#!/usr/bin/env bash
# test-release.sh: tries release.sh's notary verdict and the wiring of its two submissions (notarytool stubbed), its
# reading of syspolicy_check, its version, tag and changelog refusals (with changelog-section.sh) and its archive time
# limit, and the release workflow's tag and branch check (.github/scripts/check-release-ref.sh, against a throwaway
# repository), on canned input, without Apple, a keychain, the network or a build. Those paths first run for real on a
# release, so they are tried here. Sources release.sh, which defines only functions until its last line. One ok/FAIL
# line per case; exit 1 if any failed.
set -euo pipefail
cd "$(dirname "$0")/.."
# shellcheck source=release.sh
source scripts/release.sh

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
failures=0

# expect <status> <text the output must contain, or ""> <case> <command…>
expect() {
  local want="$1" needle="$2" name="$3"; shift 3
  local got=0 said
  said=$("$@" 2>&1) || got=$?
  if [[ "$got" == "$want" && ( -z "$needle" || "$said" == *"$needle"* ) ]]; then
    echo "ok: $name"
  else
    echo "FAIL: $name (exit $got, wanted $want; output:)"
    sed 's/^/    /' <<<"$said"
    failures=$((failures + 1))
  fi
}
canned() { printf '%s' "$2" >"$WORK/$1"; echo "$WORK/$1"; }

ID="2efe2717-52ef-43a5-96dc-0797e4ca1041"
accepted=$(canned accepted.json "{\"id\":\"$ID\",\"message\":\"Processing complete\",\"status\":\"Accepted\"}")
invalid=$(canned invalid.json "{\"id\":\"$ID\",\"message\":\"Processing complete\",\"status\":\"Invalid\"}")
in_progress=$(canned in-progress.json "{\"id\":\"$ID\",\"message\":\"Processing\",\"status\":\"In Progress\"}")
no_status=$(canned no-status.json "{\"id\":\"$ID\"}")
malformed=$(canned malformed.txt "Error: HTTP status code: 401. Unable to authenticate.")
empty=$(canned empty.json "")
log_accepted=$(canned log-accepted.json "{\"logFormatVersion\":1,\"jobId\":\"$ID\",\"status\":\"Accepted\",\"statusSummary\":\"Ready for distribution\",\"issues\":null,\"ticketContents\":[{\"path\":\"Restorey-0.1.0.dmg\"}]}")
log_other_job=$(canned log-other.json "{\"logFormatVersion\":1,\"jobId\":\"00000000-0000-0000-0000-000000000000\",\"status\":\"Accepted\",\"issues\":null}")
log_invalid=$(canned log-invalid.json "{\"logFormatVersion\":1,\"jobId\":\"$ID\",\"status\":\"Invalid\",\"statusSummary\":\"Archive contains critical validation errors\",\"issues\":[{\"severity\":\"error\",\"code\":null,\"path\":\"Restorey-0.1.0.dmg/Restorey.app/Contents/Helpers/restic\",\"message\":\"The signature does not include a secure timestamp.\",\"docUrl\":null,\"architecture\":\"arm64\"},{\"severity\":\"error\",\"code\":null,\"path\":\"Restorey-0.1.0.dmg/Restorey.app/Contents/MacOS/Restorey\",\"message\":\"The executable does not have the hardened runtime enabled.\",\"docUrl\":null,\"architecture\":\"arm64\"}]}")

echo "notary verdict:"
expect 0 "status Accepted (notarytool exit 0)" "Accepted, exit 0" notary_verdict "$accepted" "$log_accepted" 0
expect 0 "(the notary log lists no issues)" "Accepted with a non-zero exit still passes: the JSON decides" notary_verdict "$accepted" "$log_accepted" 1
expect 1 "secure timestamp" "Invalid with exit 0 fails and prints the log's issues" notary_verdict "$invalid" "$log_invalid" 0
expect 1 "hardened runtime" "Invalid with exit 1 fails, every issue printed" notary_verdict "$invalid" "$log_invalid" 1
expect 1 "status 'In Progress'" "a wait that ran out (In Progress, no log) fails" notary_verdict "$in_progress" "" 1
expect 1 "status 'none'" "a reply with an id but no status fails" notary_verdict "$no_status" "" 0
expect 1 "Unable to authenticate" "a reply that isn't JSON fails and is shown" notary_verdict "$malformed" "" 69
expect 1 "gave no reply and no submission id" "an empty reply fails" notary_verdict "$empty" "" 0
expect 1 "couldn't be fetched" "Accepted without its log fails: the log is always kept" notary_verdict "$accepted" "" 0
expect 1 "isn't submission $ID's Accepted log" "Accepted with another submission's log fails" notary_verdict "$accepted" "$log_other_job" 0

echo "syspolicy_check findings:"
clean=$(canned sp-clean.json '{"output": []}')
ticket_missing=$(canned sp-ticket.json '{"output": [{"SyspolicyCheckShortError" : "Notary Ticket Missing", "SyspolicyCheckErrorLevel" : "Fatal", "SyspolicyCheckLongError" : "A Notarization ticket is not stapled to this application."}]}')
warning=$(canned sp-warning.json '{"output": [{"SyspolicyCheckShortError" : "Adhoc Signed App", "SyspolicyCheckErrorLevel" : "Warning", "SyspolicyCheckLongError" : "This app is adhoc signed."}]}')
fatal=$(canned sp-fatal.json '{"output": [{"SyspolicyCheckShortError" : "Notary Ticket Missing", "SyspolicyCheckErrorLevel" : "Fatal", "SyspolicyCheckLongError" : "A Notarization ticket is not stapled to this application."}, {"SyspolicyCheckShortError" : "Codesign Error", "SyspolicyCheckErrorLevel" : "Fatal", "SyspolicyCheckLongError" : "The code signature does not fully cover the bundle'"'"'s Info.plist."}]}')
expect 0 "no findings" "no findings passes" syspolicy_findings_pass "$clean"
expect 1 "Notary Ticket Missing" "Notary Ticket Missing fails: the app itself must be stapled" \
  syspolicy_findings_pass "$ticket_missing"
expect 0 "Adhoc Signed App" "a Warning alone passes, and is shown" syspolicy_findings_pass "$warning"
expect 1 "Codesign Error" "any other Fatal finding fails" syspolicy_findings_pass "$fatal"
expect 1 "no readable findings" "output that isn't JSON fails" syspolicy_findings_pass "$malformed"

# notarise's own wiring, with xcrun replaced by a function: the reply and the log go to files named for the
# submission, so the app's and the DMG's never overwrite each other, and a verdict other than Accepted stops the run.
echo "two submissions (notarytool stubbed):"
OUT="$WORK/out"
mkdir -p "$OUT"
notary_auth=(--keychain-profile test-profile)
STUB_VERDICT=Accepted
xcrun() {
  [[ "$1" == notarytool ]] || return 99
  case "$2" in
    submit)
      echo "$*" >"$WORK/submit-arguments"
      printf '{"id":"%s","message":"Processing complete","status":"%s"}' "$ID-$(basename "$3")" "$STUB_VERDICT" ;;
    log) printf '{"logFormatVersion":1,"jobId":"%s","status":"%s","issues":null}' "$3" "$STUB_VERDICT" >"${!#}" ;;
  esac
}
# Two waits must fit the workflow's 105-minute job beside the tests and the archive (release.yml).
expect 0 "waits up to 25 minutes" "the app's zip is notarised, and the wait is said to be 25 minutes" \
  notarise "$WORK/Restorey-app-for-notary.zip" "-app"
expect 0 "--wait --timeout 25m " "notarytool is told to wait 25 minutes" cat "$WORK/submit-arguments"
expect 0 "status Accepted" "then the DMG" notarise "$WORK/Restorey-0.1.0.dmg" ""
expect 0 "" "the app's log is kept as notary-log-app.json" \
  test "$(json_value "$OUT/notary-log-app.json" jobId)" == "$ID-Restorey-app-for-notary.zip"
expect 0 "" "the DMG's log is kept as notary-log.json" \
  test "$(json_value "$OUT/notary-log.json" jobId)" == "$ID-Restorey-0.1.0.dmg"
STUB_VERDICT=Invalid
expect 1 "status 'Invalid'" "an Invalid verdict on the app stops the run" notarise "$WORK/Restorey-app-for-notary.zip" "-app"
unset -f xcrun

echo "Config refusals:"
cfg() { printf "$2" >"$WORK/$1"; echo "$WORK/$1"; }
expect 0 "" "no Local.xcconfig passes" local_config_is_team_only "$WORK/absent.xcconfig"
expect 0 "" "the team alone passes" local_config_is_team_only "$(cfg team.xcconfig 'DEVELOPMENT_TEAM = X72LEXP4DY\n')"
expect 0 "" "comments, blank lines and free spacing pass" \
  local_config_is_team_only "$(cfg commented.xcconfig '// mine\n\n  DEVELOPMENT_TEAM=X72LEXP4DY  \n   // more\n')"
expect 0 "" "a team line with no final newline passes" local_config_is_team_only "$(cfg nonl.xcconfig 'DEVELOPMENT_TEAM = X72LEXP4DY')"
expect 1 "" "another setting fails" \
  local_config_is_team_only "$(cfg extra.xcconfig 'DEVELOPMENT_TEAM = X72LEXP4DY\nSWIFT_ACTIVE_COMPILATION_CONDITIONS = FAST\n')"
expect 1 "" "another team fails" local_config_is_team_only "$(cfg other.xcconfig 'DEVELOPMENT_TEAM = AAAAAAAAAA\n')"
expect 1 "" "the team set twice fails" \
  local_config_is_team_only "$(cfg twice.xcconfig 'DEVELOPMENT_TEAM = X72LEXP4DY\nDEVELOPMENT_TEAM = X72LEXP4DY\n')"
expect 1 "" "an #include fails" local_config_is_team_only "$(cfg include.xcconfig '#include "Other.xcconfig"\n')"
# A throwaway repository with the same ignore rule as this one.
repo="$WORK/repo"
mkdir -p "$repo/Config"
git -C "$repo" init -q
printf 'Config/Local.xcconfig\n*.secret\n' >"$repo/.gitignore"
printf 'DEVELOPMENT_TEAM = X72LEXP4DY\n' >"$repo/Config/Local.xcconfig"
expect 0 "" "Local.xcconfig alone isn't reported" test -z "$(cd "$repo" && ignored_config_files)"
: >"$repo/Config/Signing.secret"
expect 0 "" "another ignored file under Config/ is reported" test "$(cd "$repo" && ignored_config_files)" == "Config/Signing.secret"

# The runs below set TAG_VERSION themselves: the release workflow runs these tests with the tag's TAG_VERSION exported.
in_dir() { local dir="$1"; shift; (cd "$dir" && "$@"); }
# shellcheck disable=SC2034 # read by the function it runs
with_tag() { local TAG_VERSION="$1"; shift; "$@"; }
without_tag() { (unset TAG_VERSION; "$@"); }

echo "the version and the tag:"
project() { mkdir -p "$WORK/project-$1"; printf '%b' "$2" >"$WORK/project-$1/project.yml"; echo "$WORK/project-$1"; }
expect 0 "0.1.0" "MARKETING_VERSION is read from project.yml" \
  in_dir "$(project plain 'settings:\n  base:\n    MARKETING_VERSION: 0.1.0\n    CURRENT_PROJECT_VERSION: 1\n')" \
  marketing_version
expect 0 "12.3.45" "a quoted MARKETING_VERSION is read too" \
  in_dir "$(project quoted '    MARKETING_VERSION: "12.3.45"\n')" marketing_version
expect 1 "project.yml must set MARKETING_VERSION exactly once" "a missing MARKETING_VERSION fails" \
  in_dir "$(project missing 'settings:\n  base:\n    CURRENT_PROJECT_VERSION: 1\n')" marketing_version
expect 1 "project.yml must set MARKETING_VERSION exactly once" "MARKETING_VERSION set twice fails" \
  in_dir "$(project twice '    MARKETING_VERSION: 0.1.0\n    MARKETING_VERSION: 0.2.0\n')" marketing_version
expect 1 "project.yml's MARKETING_VERSION is '0.1', not X.Y.Z" "a two-part MARKETING_VERSION fails" \
  in_dir "$(project short '    MARKETING_VERSION: 0.1\n')" marketing_version
expect 1 "project.yml's MARKETING_VERSION is 'v0.1.0', not X.Y.Z" "a v-prefixed MARKETING_VERSION fails" \
  in_dir "$(project prefixed '    MARKETING_VERSION: v0.1.0\n')" marketing_version
expect 1 "project.yml's MARKETING_VERSION is '0.1.0-beta', not X.Y.Z" "a pre-release MARKETING_VERSION fails" \
  in_dir "$(project beta '    MARKETING_VERSION: 0.1.0-beta\n')" marketing_version
expect 0 "" "a tag that matches passes" with_tag 0.1.0 refuse_unless_tag_matches 0.1.0
expect 0 "" "no tag (a desk run or a dry run) passes" without_tag refuse_unless_tag_matches 0.1.0
expect 1 "error: the tag says 9.9.9 but project.yml's MARKETING_VERSION is 0.1.0" "a tag that doesn't match fails" \
  with_tag 9.9.9 refuse_unless_tag_matches 0.1.0
expect 1 "error: the tag says 0.1.00 but project.yml's MARKETING_VERSION is 0.1.0" "a tag is compared as text" \
  with_tag 0.1.00 refuse_unless_tag_matches 0.1.0

echo "the changelog's section and date:"
changelog() {
  mkdir -p "$WORK/changelog-$1"
  printf '%b' "$2" >"$WORK/changelog-$1/CHANGELOG.md"
  echo "$WORK/changelog-$1/CHANGELOG.md"
}
section() { scripts/changelog-section.sh "$@"; }
top='# Changelog\n\nIntro.\n\n'
good=$(changelog good "$top"'## [0.1.0] - 2026-12-02\n\nThe first release.\n\n### Added\n\n- A thing.\n\n## [0.0.9] - 2026-11-01\n\n- Older.\n\n[0.1.0]: https://example.invalid\n')
expect 0 $'The first release.\n\n### Added\n\n- A thing.' "the section is printed without its heading or the next one" \
  section 0.1.0 "$good"
expect 1 "CHANGELOG.md has no section for 0.2.0" "a missing section fails" section 0.2.0 "$good"
expect 1 "CHANGELOG.md's section for 0.1.0 is empty" "an empty section fails" \
  section 0.1.0 "$(changelog empty "$top"'## [0.1.0] - 2026-12-02\n\n\n## [0.0.9] - 2026-11-01\n\n- Older.\n')"
expect 1 "CHANGELOG.md's section for 0.1.0 has no entries" "a section of sub-headings alone fails" \
  section 0.1.0 "$(changelog headings "$top"'## [0.1.0] - 2026-12-02\n\n### Added\n\n### Fixed\n\n## [0.0.9] - 2026-11-01\n\n- Older.\n')"
prefixes=$(changelog prefixes "$top"'## [0.1.01] - 2026-12-02\n\n- Not this.\n\n## [0.1.0-beta] - 2026-11-30\n\n- Nor this.\n')
expect 1 "CHANGELOG.md has no section for 0.1.0" "0.1.0 matches neither 0.1.01 nor 0.1.0-beta" section 0.1.0 "$prefixes"
expect 0 "- The one." "behind those, the real 0.1.0 section is found" \
  section 0.1.0 "$(changelog behind "$top"'## [0.1.0-beta] - 2026-11-30\n\n- Not this.\n\n## [0.1.0] - 2026-12-02\n\n- The one.\n')"
expect 0 "#12 The issue numbered 12 is fixed." "an entry starting with # but no space isn't a heading" \
  section 0.1.0 "$(changelog issue "$top"'## [0.1.0] - 2026-12-02\n\n### Fixed\n\n#12 The issue numbered 12 is fixed.\n')"
expect 0 "" "a real date passes, 29 February in a leap year too" with_tag 0.1.0 refuse_unless_changelog_dated 0.1.0 \
  "$(changelog leap "$top"'## [0.1.0] - 2028-02-29\n\n- A thing.\n')"
expect 1 "not found" "a changelog that isn't there fails" section 0.1.0 "$WORK/absent/CHANGELOG.md"
unreleased=$(changelog unreleased "$top"'## [0.1.0] - Unreleased\n\n- A thing.\n')
expect 0 "" "a dated heading passes with a tag" with_tag 0.1.0 refuse_unless_changelog_dated 0.1.0 "$good"
expect 0 "" "Unreleased passes without a tag (a desk run or a dry run)" \
  without_tag refuse_unless_changelog_dated 0.1.0 "$unreleased"
expect 1 "error: CHANGELOG.md's heading for 0.1.0 still says Unreleased; put the release date in it and tag that commit" \
  "Unreleased fails with a tag" with_tag 0.1.0 refuse_unless_changelog_dated 0.1.0 "$unreleased"
for heading in '## [0.1.0] - 2 Dec 2026' '## [0.1.0] - 2026-12-2' '## [0.1.0]' '## [0.1.0] - 2026-12-02 (alpha)' \
    '## [0.1.0] 2026-12-02' '## [0.1.0] - 2026-13-45' '## [0.1.0] - 2026-02-30' '## [0.1.0] - 2026-02-29'; do
  expect 1 "isn't dated YYYY-MM-DD" "with a tag, '$heading' fails" with_tag 0.1.0 refuse_unless_changelog_dated 0.1.0 \
    "$(changelog odd "$top$heading"'\n\n- A thing.\n')"
done

# The workflow's first step, run against a throwaway repository: "origin" has main, and the clone has a commit off it.
echo "the workflow's tag and branch check:"
REPO=$PWD
check_ref() { in_dir "$WORK/clone" "$REPO/.github/scripts/check-release-ref.sh" "$@"; }
# Whatever the machine's git configuration: a name, no signing, main as the first branch.
gitq() {
  git -c user.name=test -c user.email=test@example.invalid -c commit.gpgsign=false -c init.defaultBranch=main "$@"
}
gitq init -q "$WORK/origin"
gitq -C "$WORK/origin" commit -q --allow-empty -m one
gitq -C "$WORK/origin" commit -q --allow-empty -m two
gitq clone -q "$WORK/origin" "$WORK/clone" 2>/dev/null
on_main=$(git -C "$WORK/clone" rev-parse HEAD)
gitq -C "$WORK/clone" checkout -q -b side
gitq -C "$WORK/clone" commit -q --allow-empty -m side
off_main=$(git -C "$WORK/clone" rev-parse HEAD)
expect 0 "Release 1.2.3 from $on_main, on main" "a tag v1.2.3 on main passes" \
  check_ref push refs/tags/v1.2.3 v1.2.3 "$on_main"
expect 0 "" "and prints TAG_VERSION=1.2.3 alone on standard output" \
  test "$(check_ref push refs/tags/v1.2.3 v1.2.3 "$on_main" 2>/dev/null)" == "TAG_VERSION=1.2.3"
for tag in v vfoo v1.2 v1.2.3.4 v1.2.3-rc1 " v1.2.3" "v1.2.3 " 1.2.3; do
  expect 1 "::error::the tag '$tag' isn't of the form vX.Y.Z" "the tag '$tag' is refused" \
    check_ref push "refs/tags/$tag" "$tag" "$on_main"
done
expect 1 "::error::the tag 'v1.2.3' is on commit $off_main, which isn't on main; tag a commit on main" \
  "a well-formed tag on a commit off main is refused" check_ref push refs/tags/v1.2.3 v1.2.3 "$off_main"
expect 0 "" "a refused tag prints nothing on standard output" \
  test -z "$(check_ref push refs/tags/v1.2.3 v1.2.3 "$off_main" 2>/dev/null || true)"
expect 1 "::error::a push run must be for a tag, not refs/heads/main" "a push of a branch is refused" \
  check_ref push refs/heads/main main "$on_main"
expect 0 "Dry run from main at $on_main" "a manual run from main passes" \
  check_ref workflow_dispatch refs/heads/main main "$on_main"
expect 0 "" "and prints no TAG_VERSION" \
  test -z "$(check_ref workflow_dispatch refs/heads/main main "$on_main" 2>/dev/null)"
expect 1 "::error::a dry run must be started from main, not refs/heads/side" "a manual run from another branch is refused" \
  check_ref workflow_dispatch refs/heads/side side "$off_main"
expect 1 "::error::unexpected event pull_request" "any other event is refused" \
  check_ref pull_request refs/pull/1/merge 1/merge "$on_main"

# The marker sleeps carry this run's process ID, so a concurrent run in another checkout can't be mistaken for one of
# these. They end by themselves after 90 s, so a limit that does nothing fails here (status, time) rather than hangs.
echo "archive time limit:"
marker1="90.${$}1" marker2="90.${$}2" marker3="90.${$}3"
expect 0 "" "a command that finishes in time keeps its status (0)" run_with_limit 5 "$WORK/run.log" true
expect 1 "" "a command that finishes in time keeps its status (1)" run_with_limit 5 "$WORK/run.log" false
start=$SECONDS
expect 124 "" "a command still running at the limit is stopped with status 124" \
  run_with_limit 2 "$WORK/run.log" /bin/bash -c "sleep $marker1 & sleep $marker2; wait"
# About 3 s when it works; 90 s if the limit did nothing.
expect 0 "" "it was stopped at the limit, not left to finish ($((SECONDS - start)) s)" test $((SECONDS - start)) -lt 30
sleep 1
expect 1 "" "nothing it started is left running" pgrep -f "^sleep 90\\.${$}[12]\$"
start=$SECONDS
expect 124 "" "a command that ignores TERM is still stopped at the limit" \
  run_with_limit 2 "$WORK/run.log" /bin/bash -c "trap '' TERM; sleep $marker3 & wait"
# About 8 s when it works (the limit, 5 s of TERM, then KILL); 90 s if KILL never came.
expect 0 "" "it was killed after the 5 s grace, not left running ($((SECONDS - start)) s)" test $((SECONDS - start)) -lt 45
sleep 1
expect 1 "" "nothing that ignored TERM is left running" pgrep -f "^sleep 90\\.${$}3\$"

if (( failures > 0 )); then
  echo "test-release: $failures case(s) failed"
  exit 1
fi
echo "test-release: OK"
