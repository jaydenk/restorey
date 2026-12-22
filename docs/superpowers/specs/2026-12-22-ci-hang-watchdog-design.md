# A watchdog for hung CI runs: design

22 Dec 2026. **Status: proposed, awaiting the owner's approval.** Roadmap: [0.3.0](../../roadmap-0.3.0.md), item 3.

## Why

On 11 Dec 2026 a CI run on PR #16 (run 48659053529, attempt 1) ran to the job's 45-minute limit. GitHub cancelled the
job and kept no log, so nobody knows which step hung. The re-run passed, and so did six full local runs. A release
went out on a re-run of a failure nobody could explain.

The next hang should explain itself: which step, which process, and what each of its threads was doing.

## Goal and non-goals

- **Goal:** when `scripts/ci.sh` is still running close to the job limit, it records where it is stuck, saves that
  where the workflow can upload it, and fails by itself, so the job ends as an ordinary failure with its log intact.
- **Not a goal:** fixing the hang, or the three timing tests that fail under load. Those need the evidence first.
- **Must not:** make a healthy run slower, or fail a run that would have finished.

## Approaches

1. **One deadline for the whole script, with sampling (recommended).** `ci.sh` starts a background watchdog. If the
   script is still going at the deadline, the watchdog records the step, samples the stuck processes, stops them and
   makes the script exit non-zero. One number to tune, and it catches a hang in any step, including ones added later.
2. **A time limit per step.** It names the step by construction and fails sooner, but every step needs its own limit,
   the limits drift as the suite grows, and a wrong one fails a healthy run on a slow runner. The runner's speed
   already varies by a factor of two.
3. **GitHub's `timeout-minutes` on the step.** No script change, but it is the mechanism that already lost the log,
   and it cannot sample a process.

Approach 1, with one thing borrowed from 2: `step()` records the step's name and start time, so the report says which
step was running and for how long.

## Design

**Files**

- `scripts/lib/ci-watchdog.sh`: the watchdog, sourced by `ci.sh`. Kept apart so it can be tested without running CI.
- `scripts/test-ci-watchdog.sh`: its test, run from `ci.sh` beside `scripts/test-release.sh`.
- `scripts/ci.sh`: sources the library, starts the watchdog after `mkdir -p build`, and stops it on exit.
- `.github/workflows/ci.yml`: on failure, uploads `build/hang/` and the test logs in `build/`.

**Behaviour**

- The deadline is 38 minutes from the script's start, set by `RESTOREY_CI_DEADLINE_SECONDS` (default 2280). The job
  limit stays 45, which leaves 7 minutes for sampling and the upload. Healthy runs take 24 to 27 minutes on the
  runner.
- `step()` also writes the step's name and start time to `build/ci-current-step`.
- At the deadline the watchdog writes to `build/hang/`:
  - `summary.txt`: the step's name, how long it had run, the load average and the free memory;
  - `processes.txt`: the script's descendant processes (`ps`, with elapsed time and processor time);
  - `sample-<pid>-<name>.txt`: `/usr/bin/sample <pid> 5` for each descendant that is a test or build process
    (`swiftpm-testing-helper`, `xctest`, `swift-test`, `swift-build`, `xcodebuild`, `restic`), at most 8 of them;
  - the last 200 lines of the log the current step was writing.
- It then prints `error: CI checks still running after 38 minutes, in step "<name>"; see build/hang/`, sends the
  script's descendants `TERM` and, 10 seconds later, `KILL`, and the script exits with status 124.
- When the script finishes by itself, an `EXIT` trap stops the watchdog. Nothing is written.

**What a sample holds.** Stack frames, thread names and loaded library paths. On the runner those are the checkout's
paths. On a developer's Mac the files stay in `build/`, which git ignores.

**Failure modes**

- `sample` hangs or is refused: each call is limited to 20 seconds and a failure is noted in `summary.txt`; the
  watchdog carries on to stop the processes.
- A descendant ignores `TERM`: `KILL` follows.
- The watchdog itself fails: the job limit is still there, as today.

## Tests

`scripts/test-ci-watchdog.sh`, with a 2-second deadline and no real test run:

- a child that sleeps for 10 minutes is stopped, the exit status is 124, and `build/hang/` holds the step's name, the
  process list and a sample;
- a script that finishes inside the deadline exits 0, leaves no `build/hang/`, and leaves no watchdog process;
- a failing step keeps its own exit status, not 124;
- a child that ignores `TERM` is still stopped.

## Left to the builder

The shell mechanics (process groups or a walk of the process tree; how the main script is told to exit), within
bash 3.2 as shipped by macOS.
