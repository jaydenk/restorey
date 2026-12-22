# shellcheck shell=bash
# ci-watchdog.sh: stops a CI run that hangs and records where, before GitHub's job limit cancels it and loses the log.
# Sourced by scripts/ci.sh; tried by scripts/test-ci-watchdog.sh. Design:
# docs/superpowers/specs/2026-12-22-ci-hang-watchdog-design.md. For bash 3.2, as macOS ships it.
#
#   ci_watchdog_start <build folder>   start it; sets the script's EXIT and USR1 traps
#   ci_watchdog_step <name> [log]      the step that is starting, and the log it writes
#
# If the script is still running after RESTOREY_CI_DEADLINE_SECONDS (default 2280, 38 minutes), the watchdog writes
# <build folder>/hang/, stops every process the script started, and the script exits 124. If the script ends first, its
# EXIT trap stops the watchdog and its exit status is its own.

ci_watchdog_start() {
  _ci_deadline="${RESTOREY_CI_DEADLINE_SECONDS:-2280}"
  if [[ ! "$_ci_deadline" =~ ^[1-9][0-9]*$ ]]; then
    echo "error: RESTOREY_CI_DEADLINE_SECONDS must be a whole number of seconds above 0, not '$_ci_deadline'" >&2
    exit 1
  fi
  _ci_build="$1"
  _ci_hang="$_ci_build/hang"
  rm -rf "$_ci_hang"
  ci_watchdog_step "Start"
  _ci_watchdog_main &
  _ci_watchdog_pid=$!
  trap _ci_watchdog_finish EXIT
  # The watchdog's word to stop. bash acts on it once the command in the foreground has ended, so nothing after the hung
  # step runs, whatever the script does about a step that fails.
  trap 'exit 124' USR1
}

ci_watchdog_step() {
  printf '%s\n%s\n%s\n' "$1" "$(date +%s)" "${2:-}" >"$_ci_build/ci-current-step"
}

# The script's EXIT trap. It never calls exit unless the watchdog stopped the run, so bash keeps the script's own status.
# Past the deadline the watchdog ignores TERM, and waiting for it here lets it finish off what ignores TERM.
_ci_watchdog_finish() {
  trap '' USR1
  kill -TERM "$_ci_watchdog_pid" 2>/dev/null || true
  local verdict=0
  wait "$_ci_watchdog_pid" 2>/dev/null || verdict=$?
  if [[ "$verdict" -eq 124 ]]; then exit 124; fi
}

# Everything below runs in the watchdog's own process, a background subshell of the script.

_ci_watchdog_main() {
  set +e
  trap - EXIT USR1
  # $$ is the script's process ID even in here; bash 3.2 has no BASHPID for this one.
  _ci_self=$(exec sh -c 'echo $PPID')
  # shellcheck disable=SC2046 # one process ID per word
  trap 'kill -TERM $(_ci_tree "$_ci_self") 2>/dev/null; wait; exit 0' TERM

  # Counted in naps, not on the clock: a Mac that sleeps in the middle of a run must not wake up past the deadline.
  local left="$_ci_deadline" nap
  while [[ "$left" -gt 0 ]]; do
    nap=10
    if [[ "$left" -lt "$nap" ]]; then nap="$left"; fi
    _ci_nap "$nap"
    left=$((left - nap))
    kill -0 "$$" 2>/dev/null || exit 0 # the script was killed outright, so its EXIT trap never ran
  done

  local name
  name=$(sed -n 1p "$_ci_build/ci-current-step")
  # In a process of its own: whatever goes wrong while recording, the run is still stopped.
  _ci_record &
  wait $!
  trap '' TERM
  echo "error: CI checks still running after $(_ci_duration "$_ci_deadline"), in step \"$name\"; see $_ci_hang/" >&2
  _ci_stop_everything
  exit 124
}

# In the background and waited for, so a TERM is acted on at once. With no output of the script's held open.
_ci_nap() {
  sleep "$1" >/dev/null 2>&1 &
  wait $!
}

_ci_duration() {
  if [[ $(($1 % 60)) -eq 0 ]]; then echo "$(($1 / 60)) minutes"; else echo "$1 seconds"; fi
}

# _ci_tree <process ID> [ID to leave out, with its own descendants]: the descendants, parents before children.
_ci_tree() {
  ps -ax -o pid= -o ppid= | awk -v root="$1" -v skip="${2:-}" '
    { children[$2] = children[$2] " " $1 }
    END {
      queue[1] = root; last = 1
      for (i = 1; i <= last; i++) {
        n = split(children[queue[i]], found, " ")
        for (j = 1; j <= n; j++) if (found[j] != skip) { queue[++last] = found[j]; print found[j] }
      }
    }'
}

# The script's descendants, without the watchdog's.
_ci_descendants() { _ci_tree "$$" "$_ci_self"; }

# _ci_ps <process IDs, one per line> <ps options…>
_ci_ps() {
  local list
  list=$(tr '\n' ',' <<<"$1")
  shift
  ps "$@" -p "${list%,}"
}

# Those of the process IDs still running; one that has ended but isn't waited for yet (a zombie) doesn't count.
_ci_alive() {
  [[ -n "$1" ]] || return 0
  _ci_ps "$1" -o pid= -o stat= | awk '$2 !~ /^Z/ { print $1 }'
}

_ci_record() {
  mkdir -p "$_ci_hang"
  local summary="$_ci_hang/summary.txt" name started log pids
  { read -r name; read -r started; read -r log; } <"$_ci_build/ci-current-step"
  pids=$(_ci_descendants)
  {
    echo "Step: $name"
    echo "Running for: $(($(date +%s) - started)) seconds"
    echo "Deadline: $_ci_deadline seconds after the script started"
    echo "Load average: $(sysctl -n vm.loadavg)"
    # macOS keeps few pages free; the inactive ones can be reclaimed too.
    echo "Free memory: $(vm_stat | awk '
      /page size of/ { size = $8 }
      /^Pages free/ { free = $3 }
      /^Pages inactive/ { inactive = $3 }
      END { printf "%d MB, and %d MB inactive", free * size / 1048576, inactive * size / 1048576 }')"
  } >"$summary"
  if [[ -n "$pids" ]]; then
    _ci_ps "$pids" -ww -o pid,ppid,pgid,stat,etime,time,command >"$_ci_hang/processes.txt"
  else
    echo "The script had no processes running." >"$_ci_hang/processes.txt"
  fi
  if [[ -n "$log" ]]; then
    tail -n 200 "$log" >"$_ci_hang/last-lines-$(basename "$log")" 2>>"$summary"
  fi

  local pid command taken=0
  while read -r pid command; do
    command="${command##*/}"
    case "$command" in
      swiftpm-testing-helper | xctest | swift-test | swift-build | xcodebuild | restic) ;;
      *) continue ;;
    esac
    taken=$((taken + 1))
    if [[ "$taken" -gt 8 ]]; then
      echo "More than 8 processes to sample; the rest are only in processes.txt." >>"$summary"
      break
    fi
    _ci_sample "$pid" "$command" >>"$summary"
  done < <(_ci_names "$pids")
}

# Each process's ID and executable. One ps per process keeps the order, parents first, so a storm of restic processes
# can't crowd the test runner out of the 8 samples.
_ci_names() {
  local pid
  for pid in $1; do ps -o pid= -o comm= -p "$pid"; done
}

# _ci_sample <process ID> <name>: 5 seconds of its threads' stacks. sample itself gets 20 seconds; macOS has no timeout.
_ci_sample() {
  local out="$_ci_hang/sample-$1-$2.txt" said="$_ci_hang/.sample-output" sampler waited=0 status=0
  /usr/bin/sample "$1" 5 -file "$out" </dev/null >"$said" 2>&1 &
  sampler=$!
  while kill -0 "$sampler" 2>/dev/null; do
    if [[ "$waited" -ge 20 ]]; then
      kill -KILL "$sampler" 2>/dev/null
      wait "$sampler" 2>/dev/null
      echo "Not sampled: $1 $2 (sample was still running after 20 seconds)"
      rm -f "$said"
      return
    fi
    _ci_nap 1
    waited=$((waited + 1))
  done
  wait "$sampler" || status=$?
  if [[ "$status" -eq 0 && -s "$out" ]]; then
    echo "Sampled: $1 $2"
  else
    echo "Not sampled: $1 $2 (sample exited $status: $(tail -n 1 "$said"))"
  fi
  rm -f "$said"
}

# TERM, up to 10 seconds, then KILL. The list is taken before the TERM: a process whose parent stops first is no longer
# the script's descendant, so it couldn't be found afterwards.
_ci_stop_everything() {
  local targets pid waited=0
  targets=$(_ci_descendants)
  kill -USR1 "$$" 2>/dev/null
  # shellcheck disable=SC2086 # one process ID per word, here and below
  kill -TERM $targets 2>/dev/null
  while [[ "$waited" -lt 10 && -n "$(_ci_alive "$targets")" ]]; do
    _ci_nap 1
    waited=$((waited + 1))
  done
  # What is left, what it has started since, and anything the script started after the list was taken.
  targets=$(_ci_alive "$targets")
  targets="$targets $(for pid in $targets; do _ci_tree "$pid"; done) $(_ci_descendants)"
  # shellcheck disable=SC2086
  kill -KILL $targets 2>/dev/null
}
