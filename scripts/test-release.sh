#!/usr/bin/env bash
# test-release.sh: tries release.sh's notary verdict, its reading of syspolicy_check and its archive time limit on
# canned input, without Apple, a keychain or a build. Those paths first run for real on a release, so they are tried
# here. Sources release.sh, which defines only functions until its last line. One ok/FAIL line per case; exit 1 if any
# failed.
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
expect 1 "has no submission id" "an empty reply fails" notary_verdict "$empty" "" 0
expect 1 "couldn't be fetched" "Accepted without its log fails: the log is always kept" notary_verdict "$accepted" "" 0
expect 1 "isn't submission $ID's Accepted log" "Accepted with another submission's log fails" notary_verdict "$accepted" "$log_other_job" 0

echo "syspolicy_check findings:"
clean=$(canned sp-clean.json '{"output": []}')
ticket_missing=$(canned sp-ticket.json '{"output": [{"SyspolicyCheckShortError" : "Notary Ticket Missing", "SyspolicyCheckErrorLevel" : "Fatal", "SyspolicyCheckLongError" : "A Notarization ticket is not stapled to this application."}]}')
warning=$(canned sp-warning.json '{"output": [{"SyspolicyCheckShortError" : "Adhoc Signed App", "SyspolicyCheckErrorLevel" : "Warning", "SyspolicyCheckLongError" : "This app is adhoc signed."}]}')
fatal=$(canned sp-fatal.json '{"output": [{"SyspolicyCheckShortError" : "Notary Ticket Missing", "SyspolicyCheckErrorLevel" : "Fatal", "SyspolicyCheckLongError" : "A Notarization ticket is not stapled to this application."}, {"SyspolicyCheckShortError" : "Codesign Error", "SyspolicyCheckErrorLevel" : "Fatal", "SyspolicyCheckLongError" : "The code signature does not fully cover the bundle'"'"'s Info.plist."}]}')
expect 0 "no findings" "no findings passes" syspolicy_findings_pass "$clean" 1
expect 0 "only the DMG is stapled" "only Notary Ticket Missing passes when spctl accepts the app as notarised" \
  syspolicy_findings_pass "$ticket_missing" 1
expect 1 "Notary Ticket Missing" "Notary Ticket Missing fails when spctl doesn't accept the app as notarised" \
  syspolicy_findings_pass "$ticket_missing" 0
expect 0 "Adhoc Signed App" "a Warning alone passes, and is shown" syspolicy_findings_pass "$warning" 1
expect 1 "Codesign Error" "any other Fatal finding fails" syspolicy_findings_pass "$fatal" 1
expect 1 "no readable findings" "output that isn't JSON fails" syspolicy_findings_pass "$malformed" 1

echo "archive time limit:"
expect 0 "" "a command that finishes in time keeps its status (0)" run_with_limit 5 "$WORK/run.log" true
expect 1 "" "a command that finishes in time keeps its status (1)" run_with_limit 5 "$WORK/run.log" false
start=$SECONDS
expect 124 "" "a command still running at the limit is stopped with status 124" \
  run_with_limit 2 "$WORK/run.log" /bin/bash -c 'sleep 4321 & sleep 4322; wait'
expect 0 "" "it was stopped at the limit, not left to finish ($((SECONDS - start)) s)" test $((SECONDS - start)) -lt 10
sleep 1
expect 1 "" "nothing it started is left running" pgrep -f "sleep 432[12]"

if (( failures > 0 )); then
  echo "test-release: $failures case(s) failed"
  exit 1
fi
echo "test-release: OK"
