#!/usr/bin/env bash
# test-ci-watchdog.sh: tries ci.sh's watchdog (scripts/lib/ci-watchdog.sh) on a small stand-in for ci.sh, in a temporary
# folder: a hung step, a step that ignores TERM, a run that finishes and a step that fails. No tests, no build. One
# ok/FAIL line per check; exit 1 if any failed. About 25 seconds, most of it the 5-second sample and the
# 10 seconds before a KILL.
set -euo pipefail
cd "$(dirname "$0")/.."

LIBRARY="$PWD/scripts/lib/ci-watchdog.sh"
WORK=$(mktemp -d)
failures=0
groups=""

# Every stand-in runs in a process group of its own, so whatever it leaves behind can be found and stopped.
cleanup() {
  local group
  for group in $groups; do pkill -KILL -g "$group" . 2>/dev/null || true; done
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
  finishes)
    step "A step that finishes" build/finish.log
    echo done | tee build/finish.log ;;
  fails)
    step "A step that fails" build/fail.log
    (exit 7) 2>&1 | tee build/fail.log ;;
esac
STAND_IN

# run <case> <deadline in seconds>: sets status, group (its process group), dir and output. Run by macOS's own bash 3.2,
# the oldest that ci.sh meets. Stopped after LIMIT seconds, so a watchdog that doesn't work fails here and can't hang CI.
LIMIT="${WATCHDOG_TEST_LIMIT:-60}"
run() {
  dir="$WORK/$1"
  output="$dir/output.txt"
  mkdir -p "$dir"
  set -m
  RESTOREY_CI_DEADLINE_SECONDS="$2" /bin/bash "$WORK/stand-in.sh" "$LIBRARY" "$dir" "$1" >"$output" 2>&1 &
  group=$!
  set +m
  groups="$groups $group"
  status=0
  local waited=0
  while kill -0 "$group" 2>/dev/null && [[ "$waited" -lt "$LIMIT" ]]; do
    sleep 1
    waited=$((waited + 1))
  done
  if [[ "$waited" -ge "$LIMIT" ]]; then
    echo "stopped by the test after $LIMIT seconds" >>"$output"
    pkill -KILL -g "$group" . || true
  fi
  wait "$group" 2>/dev/null || status=$?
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

echo "a step that hangs:"
run hangs 2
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
run ignores-term 2
check "the script exits 124" exited 124
check "every process it started is stopped" nothing_left

# These two get a long deadline: a watchdog that was left behind is then still there to be found.
echo "a run that finishes:"
run finishes 60
check "the script exits 0" exited 0
check "no watchdog is left" nothing_left
check "there is no build/hang" no_hang_folder

echo "a step that fails:"
run fails 60
check "the script keeps the step's exit status, 7" exited 7
check "no watchdog is left" nothing_left
check "there is no build/hang" no_hang_folder

if [[ "$failures" -gt 0 ]]; then
  echo "test-ci-watchdog: $failures check(s) failed"
  exit 1
fi
echo "test-ci-watchdog: OK"
