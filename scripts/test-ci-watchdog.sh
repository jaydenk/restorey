#!/usr/bin/env bash
# test-ci-watchdog.sh: tries ci.sh's watchdog (scripts/lib/ci-watchdog.sh) on a small stand-in for ci.sh, in a temporary
# folder: steps that hang in different ways, a run that finishes and a step that fails; then ci.sh itself with its tools
# stubbed. No real tests, no build. The cases run side by side, under macOS's bash 3.2 and, when another bash comes
# first on PATH (ci.sh uses that one), under it too. One ok/FAIL line per check; exit 1 if any failed. About 20 seconds.
set -euo pipefail
cd "$(dirname "$0")/.."

LIBRARY="$PWD/scripts/lib/ci-watchdog.sh"
WORK=$(mktemp -d)
# A stand-in still running after this many seconds is stopped, so a watchdog that doesn't work fails here and can't
# hang CI.
LIMIT="${WATCHDOG_TEST_LIMIT:-60}"

# Every stand-in runs in a process group of its own, so whatever it leaves behind can be found and stopped.
cleanup() {
  local group
  while read -r group; do pkill -KILL -g "$group" . 2>/dev/null || true; done < <(cat "$WORK"/groups-* 2>/dev/null)
  rm -rf "$WORK"
}
trap cleanup EXIT

# The stand-in has ci.sh's shape: the same options, a step() that tells the watchdog, and pipelines through tee.
cat >"$WORK/stand-in.sh" <<'STAND_IN'
set -euo pipefail
cd "$2"
mkdir -p build
source "$1"
step() { printf '\n==> %s\n' "$1"; ci_watchdog_step "$@"; }
ci_watchdog_start build
case "$3" in
  hangs)
    step "A step that hangs" build/hang.log
    # Named as restic, so it is one of the processes the watchdog samples. As a condition, as ci.sh runs swift test: the
    # script must stop here, not carry on into the branch for a failure.
    if ! bash -c 'echo "the last line before the hang"; (exec -a restic sleep 600); echo' 2>&1 | tee build/hang.log; then
      echo "carried on after the hang"
      exit 1
    fi
    echo "carried on after the hang" ;;
  ignores-term)
    step "A step that ignores TERM"
    bash -c 'trap "" TERM; exec sleep 600' ;;
  orphan)
    # The process that holds the pipe open has lost its parent, so it isn't among the script's descendants, and the
    # script waits for the pipe with nothing left for the watchdog to stop.
    step "A step held open by an orphan"
    held=$(bash -c '(exec -a an-orphan sleep 600) & exit 0')
    echo "carried on after the hang $held" ;;
  finishes)
    step "A step that finishes" build/finish.log
    echo done | tee build/finish.log ;;
  fails)
    step "A step that fails" build/fail.log
    (exit 7) 2>&1 | tee build/fail.log ;;
esac
STAND_IN

# A ps that never answers.
mkdir -p "$WORK/stalled"
printf '#!/bin/bash\nexec sleep 600\n' >"$WORK/stalled/ps"
chmod +x "$WORK/stalled/ps"

# ci.sh itself, in a copy of the layout it expects, with everything it runs stubbed. Its swift notes whether it was told
# not to buffer, and prints what ci.sh looks for in the logs.
stub_ci() {
  local tree="$1" name
  mkdir -p "$tree/scripts/lib" "$tree/bin"
  cp scripts/ci.sh "$tree/scripts/"
  cp "$LIBRARY" "$tree/scripts/lib/"
  for name in scripts/fetch-binaries.sh scripts/test-release.sh scripts/test-ci-watchdog.sh scripts/verify-bundle.sh \
    bin/xcodegen; do
    printf '#!/bin/bash\n' >"$tree/$name"
  done
  printf '#!/bin/bash\necho "** BUILD SUCCEEDED **"\n' >"$tree/bin/xcodebuild"
  cat >"$tree/bin/swift" <<'SWIFT'
#!/bin/bash
echo "swift $1, NSUnbufferedIO=${NSUnbufferedIO:-}" >>"$(dirname "$0")/../swift-runs.txt"
for test in aWhileGlobalQueuesAreStarved bWhileGlobalQueuesAreStarved \
  aHomeFoldersIndexOpensBrowsesTicksAndSearchesQuickly manyRunsThatExitAtOnceAllReturn; do
  echo "Test $test() passed"
done
echo "BACKUP-TREE-TIMINGS judged"
SWIFT
  chmod +x "$tree"/bin/* "$tree"/scripts/*.sh
}

# launch <case> <command…>: starts it in its own process group and folder. use <case>: waits for it to end, then sets
# status, group, dir and output for the checks.
launch() {
  local name="$1"; shift
  mkdir -p "$ROOT/$name"
  set -m
  "$@" >"$ROOT/$name/output.txt" 2>&1 &
  echo $! >"$ROOT/$name/group"
  set +m
  cat "$ROOT/$name/group" >>"$WORK/groups-$(basename "$ROOT")"
}
use() {
  dir="$ROOT/$1"
  output="$dir/output.txt"
  group=$(cat "$dir/group")
  status=0
  while kill -0 "$group" 2>/dev/null && [[ "$SECONDS" -lt "$LIMIT" ]]; do sleep 1; done
  if kill -0 "$group" 2>/dev/null; then
    echo "stopped by the test after $LIMIT seconds" >>"$output"
    pkill -KILL -g "$group" . || true
  fi
  wait "$group" 2>/dev/null || status=$?
}
# stand_in <case> <deadline in seconds> <what it does> [VARIABLE=value…]
stand_in() {
  local name="$1" deadline="$2" does="$3"; shift 3
  launch "$name" env RESTOREY_CI_DEADLINE_SECONDS="$deadline" "$@" \
    "$SHELL_UNDER_TEST" "$WORK/stand-in.sh" "$LIBRARY" "$ROOT/$name" "$does"
}

# check <what should be true> <command…>
check() {
  local name="$1"; shift
  if "$@"; then
    echo "ok: $name"
  else
    echo "FAIL: $name (exit $status; output:)"
    sed 's/^/    /' "$output"
    failures=$((failures + 1))
  fi
}
exited() { [[ "$status" == "$1" ]]; }
says() { grep -qF -- "$2" "$1" 2>/dev/null; }
never_says() { ! says "$@"; }
# A stopped process can take a moment to go; anything really left behind is still there after 3 seconds.
nothing_left() {
  for _ in 1 2 3; do
    pgrep -g "$group" . >/dev/null || return 0
    sleep 1
  done
  ! pgrep -l -g "$group" .
}
no_hang_folder() { [[ ! -e "$dir/build/hang" ]]; }
has_a_sample() { grep -qE "^Analysis of sampling" "$dir"/build/hang/sample-*-restic.txt 2>/dev/null; }
swift_unbuffered() { [[ $(grep -c "^swift test, NSUnbufferedIO=YES$" "$dir/tree/swift-runs.txt") -eq 3 ]]; }

# try_all <bash>: every case under that bash. Returns 1 if a check failed.
try_all() {
  SHELL_UNDER_TEST="$1"
  ROOT="$2"
  mkdir -p "$ROOT"
  SECONDS=0
  failures=0
  stand_in hangs 2 hangs
  stand_in ignores-term 2 ignores-term
  stand_in orphan 2 orphan
  stand_in ps-stalls 2 hangs PATH="$WORK/stalled:$PATH" RESTOREY_CI_RECORD_SECONDS=3
  # The rest get a long deadline: a watchdog that was left behind is then still there to be found.
  stand_in finishes 600 finishes
  stand_in finishes-ps-stalls 600 finishes PATH="$WORK/stalled:$PATH"
  stand_in fails 600 fails
  stub_ci "$ROOT/ci/tree"
  launch ci env RESTOREY_CI_DEADLINE_SECONDS=600 PATH="$ROOT/ci/tree/bin:$PATH" \
    "$SHELL_UNDER_TEST" "$ROOT/ci/tree/scripts/ci.sh"

  echo "a step that hangs:"
  use hangs
  check "the script exits 124" exited 124
  check "every process it started is stopped" nothing_left
  check "nothing after the hung step runs" never_says "$output" "carried on after the hang"
  check "the error names the step and the folder" says "$output" \
    'error: CI checks still running after 2 seconds, in step "A step that hangs"; see build/hang/'
  check "the summary names the step" says "$dir/build/hang/summary.txt" "A step that hangs"
  check "the process list has the hung process" says "$dir/build/hang/processes.txt" "restic 600"
  check "the hung process was sampled" has_a_sample
  check "the end of the step's log is kept" says "$dir/build/hang/last-lines-hang.log" "the last line before the hang"

  echo "a step that ignores TERM:"
  use ignores-term
  check "the script exits 124" exited 124
  check "every process it started is stopped" nothing_left

  echo "a step held open by a process that isn't a descendant any more:"
  use orphan
  check "the script is stopped itself, as a last resort (KILL, 137)" exited 137
  check "the error says so" says "$output" "stopping the script itself"
  check "nothing after the hung step runs" never_says "$output" "carried on after the hang"
  check "the list of every process has the orphan" says "$dir/build/hang/all-processes.txt" "an-orphan 600"

  echo "a hang while ps never answers:"
  use ps-stalls
  check "the script exits 124" exited 124
  check "every process it started is stopped" nothing_left
  check "the summary says the recording was cut short" says "$dir/build/hang/summary.txt" "cut short after 3 seconds"
  check "the end of the step's log is kept" says "$dir/build/hang/last-lines-hang.log" "the last line before the hang"

  echo "a run that finishes:"
  use finishes
  check "the script exits 0" exited 0
  check "no watchdog is left" nothing_left
  check "there is no build/hang" no_hang_folder
  use finishes-ps-stalls
  check "it exits 0 when ps never answers, too" exited 0
  check "and no watchdog is left" nothing_left

  echo "a step that fails:"
  use fails
  check "the script keeps the step's exit status, 7" exited 7
  check "no watchdog is left" nothing_left
  check "there is no build/hang" no_hang_folder

  # swift test holds its output back when it is piped. Stopped at the deadline, it would lose the hung test's name.
  echo "ci.sh itself, its tools stubbed:"
  use ci
  check "it passes" exited 0
  check "no watchdog is left" nothing_left
  check "its three swift test runs don't buffer their output" swift_unbuffered

  [[ "$failures" -eq 0 ]]
}

shells=(/bin/bash)
first_bash=$(command -v bash)
if [[ "$first_bash" != /bin/bash ]]; then shells+=("$first_bash"); fi
runs=()
for i in "${!shells[@]}"; do
  try_all "${shells[$i]}" "$WORK/$i" >"$WORK/report-$i.txt" 2>&1 &
  runs+=($!)
done
failed=0
for i in "${!shells[@]}"; do
  wait "${runs[$i]}" || failed=1
  echo "== $("${shells[$i]}" --version | head -n 1) (${shells[$i]})"
  cat "$WORK/report-$i.txt"
done
if [[ "$failed" -ne 0 ]]; then
  echo "test-ci-watchdog: FAILED"
  exit 1
fi
echo "test-ci-watchdog: OK"
