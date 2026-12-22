#!/usr/bin/env bash
# The CI checks. GitHub runs this too, but without Config/Local.xcconfig, so the signed
# steps run only on a Mac that has a development team configured.
# Needs Xcode 27 and XcodeGen.
set -euo pipefail
cd "$(dirname "$0")/.."

# shellcheck source=lib/ci-watchdog.sh
source scripts/lib/ci-watchdog.sh

# step <name> [the log it writes, so the watchdog can keep the end of it]
step() { printf '\n==> %s\n' "$1"; ci_watchdog_step "$@"; }
log=build/xcodebuild.log
mkdir -p build
# A run still going after 38 minutes (RESTOREY_CI_DEADLINE_SECONDS) is hung: the watchdog records where in build/hang/,
# stops it, and this script exits 124, before the workflow's 45-minute limit cancels the job and loses the log.
ci_watchdog_start build

# Run xcodebuild quietly, keep the full log, and print the tail so failures stay readable.
# build <configuration> <derived data> [xcodebuild settings…]
build() {
  local configuration="$1" derived="$2"; shift 2
  if ! xcodebuild -project Restorey.xcodeproj -scheme Restorey -configuration "$configuration" \
      -destination 'platform=macOS' -derivedDataPath "$derived" "$@" build >"$log" 2>&1; then
    tail -40 "$log" >&2
    echo "error: build failed, full log in $log" >&2
    exit 1
  fi
  grep -E "BUILD SUCCEEDED" "$log"
}

step "Fetch vendored binaries (cached)"
scripts/fetch-binaries.sh

# release.sh's notary verdict, its reading of syspolicy_check, its version, tag and changelog refusals, its archive time
# limit and the workflow's tag check first run for real on a release, so they are tried here on canned input (seconds;
# no Apple, keychain or build).
step "Release script checks (canned input)"
scripts/test-release.sh

step "Watchdog checks (a stand-in that hangs)"
scripts/test-ci-watchdog.sh

test_log=build/swift-test.log
step "Test RestoreyCore" "$test_log"
# Keep the log, and on failure repeat the failing expectations: a long run buries them. pipefail makes the
# pipeline's status swift test's, so tee can't hide a failure. swift test holds its output back when it is piped, and one
# stopped by the watchdog would lose the name of the test that hung; NSUnbufferedIO makes it write each line at once.
if ! NSUnbufferedIO=YES swift test --package-path RestoreyCore 2>&1 | tee "$test_log"; then
  echo "error: RestoreyCore tests failed (full log: $test_log). Failing expectations:" >&2
  grep -E "Expectation failed|Issue recorded|recorded an issue" "$test_log" >&2 || true
  exit 1
fi

# Deadlines under GCD starvation, on their own: these park every constrained global-queue thread in the test process,
# so they would stall other tests beside them (README: "Building from source"). Skipped in the run above.
starvation_log=build/starvation-tests.log
step "Test deadlines under GCD starvation (alone)" "$starvation_log"
NSUnbufferedIO=YES RESTOREY_STARVATION_TESTS=1 swift test --package-path RestoreyCore --skip-build --no-parallel \
  --filter GlobalQueueStarvationTests 2>&1 | tee "$starvation_log"
# A skipped suite or a filter that matches nothing would also exit 0: require both tests to have passed.
if [[ $(grep -cE "Test [A-Za-z]+WhileGlobalQueuesAreStarved\(\) passed" "$starvation_log") -ne 2 ]]; then
  echo "error: the two GCD starvation tests didn't both run and pass (log: $starvation_log)" >&2
  exit 1
fi

# The backup tree at a home folder's size, on its own: it works a core hard (half a minute on CI) and its limits are
# wall-clock, so beside the rest of the suite it measured the runner's load and held up other tests' deadlines (PR 14).
# Skipped in the run above. With it, the 400 quick processes that check an exit is never lost: 15.8 s on CI beside
# the suite, where they made a deadline test started with them miss its limit (PR 16).
timing_log=build/timing-tests.log
step "Test the backup tree's speed limits and the process storm (alone)" "$timing_log"
NSUnbufferedIO=YES RESTOREY_TIMING_TESTS=1 swift test --package-path RestoreyCore --skip-build --no-parallel \
  --filter "aHomeFoldersIndexOpensBrowsesTicksAndSearchesQuickly|manyRunsThatExitAtOnceAllReturn" 2>&1 | tee "$timing_log"
# A skipped test or a filter that matches nothing would also exit 0: require it to have run and passed.
if ! grep -q "BACKUP-TREE-TIMINGS judged" "$timing_log" ||
  ! grep -qE "Test aHomeFoldersIndexOpensBrowsesTicksAndSearchesQuickly\(\) passed" "$timing_log" ||
  ! grep -qE "Test manyRunsThatExitAtOnceAllReturn\(\) passed" "$timing_log"; then
  echo "error: the tests that run alone didn't both run and pass (log: $timing_log)" >&2
  exit 1
fi

step "Generate the Xcode project"
xcodegen generate --quiet

# verify-bundle.sh also checks the Developer window: in every Debug build (all its types found, the positive
# control) and absent from every Release build, so a Release that compiled it in fails here.
step "Build Debug (unsigned)" "$log"
build Debug build/DerivedData-unsigned CODE_SIGNING_ALLOWED=NO
scripts/verify-bundle.sh build/DerivedData-unsigned/Build/Products/Debug/RestoreyDev.app --skip-signature

# The release identity and settings are built on every run too, so a Release-only break (a
# configuration-specific name, a setting) shows up before a release is cut. Signing it is Plan 3's.
step "Build Release (unsigned)" "$log"
build Release build/DerivedData-release-unsigned CODE_SIGNING_ALLOWED=NO
scripts/verify-bundle.sh build/DerivedData-release-unsigned/Build/Products/Release/Restorey.app --skip-signature

if [[ -f Config/Local.xcconfig ]]; then
  step "Build Debug (signed)" "$log"
  build Debug build/DerivedData-signed -allowProvisioningUpdates
  scripts/verify-bundle.sh build/DerivedData-signed/Build/Products/Debug/RestoreyDev.app

  # The release signature check must tell a development-signed build from a Developer ID one: on this Debug app it
  # has to fail (no Developer ID authority, no secure timestamp, get-task-allow). Passing here means it checks nothing.
  release_check_log=build/verify-release-signing-debug.log
  step "Release signature check rejects the development-signed Debug app (positive control)" "$release_check_log"
  if scripts/verify-release-signing.sh build/DerivedData-signed/Build/Products/Debug/RestoreyDev.app \
      >"$release_check_log" 2>&1; then
    cat "$release_check_log" >&2
    echo "error: verify-release-signing.sh passed a development-signed Debug app" >&2
    exit 1
  fi
  for expected in "signed by a Developer ID Application certificate" "secure timestamp" "no get-task-allow"; do
    if ! grep -q "^FAIL: .*$expected" "$release_check_log"; then
      cat "$release_check_log" >&2
      echo "error: verify-release-signing.sh failed the Debug app, but not on '$expected' (log: $release_check_log)" >&2
      exit 1
    fi
  done
  grep "^FAIL:" "$release_check_log"
  echo "(full log: $release_check_log)"

  # The keychain tests need the agent's keychain-access-groups entitlement, so they run inside the
  # signed agent (README: "Why the keychain tests need a signed host"). The agent is launched, and
  # macOS blocks a launch from ~/Documents (and Desktop, Downloads, iCloud Drive) on a privacy
  # prompt, so this build lives under ~/Library/Caches instead of build/.
  # The host is the agent's own executable, which takes its test-host branch and runs none of its start-up
  # (Ruling R66). The tests must never reach the real identity's files or the installed build: the
  # helper's negative control against the running agent is scripts/check-helper-refusal.sh, a live check.
  hosted_log=build/xcodebuild-hosted.log
  step "Hosted tests (signed agent as test host)" "$hosted_log"
  if grep -nE 'logsDirectory|applicationSupportDirectory|cachesDirectory|Library/(Logs|Application Support)|/Applications/' \
      AgentHostedTests/*.swift; then
    echo "error: a hosted test refers to the real identity's folders or the installed app (above)" >&2
    exit 1
  fi
  hosted_derived="${RESTOREY_HOSTED_DERIVED_DATA:-$HOME/Library/Caches/restorey-ci/DerivedData-hosted}"
  mkdir -p "$hosted_derived"
  if ! xcodebuild test -project Restorey.xcodeproj -scheme AgentHostedTests -configuration Debug \
      -destination 'platform=macOS' -derivedDataPath "$hosted_derived" -allowProvisioningUpdates \
      >"$hosted_log" 2>&1; then
    tail -40 "$hosted_log" >&2
    echo "error: hosted tests failed, full log in $hosted_log" >&2
    exit 1
  fi
  grep -E "^.{1,3} Test .* (passed|failed)|TEST SUCCEEDED" "$hosted_log"
  # TEST SUCCEEDED alone is also what a run that executed nothing reports.
  if ! grep -E "Test run with [1-9][0-9]* tests?" "$hosted_log"; then
    echo "error: the hosted run executed no tests, see $hosted_log" >&2
    exit 1
  fi
else
  step "Skipping signed build: Config/Local.xcconfig not found"
  echo "hosted keychain tests skipped: no signing (Config/Local.xcconfig not found)"
  if [[ -n "${GITHUB_ACTIONS:-}" ]]; then
    echo "::warning::hosted keychain tests skipped: no signing"
  fi
fi

step "All CI checks passed"
