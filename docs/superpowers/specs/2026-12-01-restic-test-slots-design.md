# A limit on tests that run restic at once — design

1 Dec 2026. Owner chose on 1 Dec 2026 to fix the test suite before merging PR #5 ("yes fix the test suite first").
This closes the flaky-tests ticket (due 8 Dec 2026: "root-cause why a real-restic fixture test needs over a minute").

## Why

GitHub's CI runner (`xcode-27`, 3–4 cores) fails tests that pass on a 10-core Mac. On `main` too: the
scheduler's fake-clock tests took 59–60 s against a 60 s limit, and `aHungNotifierHoldsEventsUpOnlyByTheTimeout`
failed its 5 s bound. PR #5 adds about 24 tests that run restic and one more restic command per runner backup, which
tipped 14 tests over.

Measured locally (1 Dec 2026, `swift test --filter AgentCoreTests`, restic processes counted every 0.5 s):

- In the first 25 s of the run, up to **118 restic processes** run at once: Swift Testing starts every test
  together, and each test that runs restic starts its own process.
- Each process spends most of its time in the repository password's key derivation (scrypt, N = 32768, r = 8, p = 8,
  which restic calibrates to about half a second): `restic cat config` takes 0.46 s of CPU and 66 MB, `restic init`
  2.5 s and 97 MB.
- After the burst, at most 2 run at once for the remaining 375 s.

On 10 cores the burst clears in 25 s. On 3–4 cores, with far less memory, it takes minutes, and every test that waits
on its own work (fake clocks polled from real tasks, timeouts measured on `ContinuousClock`) waits behind it. The
tests are not wrong; the suite oversubscribes the machine.

## Goals

- At most a fixed number of tests that run restic run at once, so other tests always get CPU.
- A test that runs restic without taking part fails loudly, rather than quietly bringing the burst back.
- No change to the app or agent: this is test infrastructure only.

## Non-goals

- Cheaper key derivation for test repositories (a pre-made repository with a low-cost key). It would cut the CPU
  itself, but needs restic's key format written by hand; not needed once the burst is gone.
- Changing `eventually`'s polling. The measurement doesn't implicate it: its 1 ms polls are cheap, and their
  iteration bound stretched with the load rather than causing it.

## Design

- **`ResticSlots`** (in `TestSupport`, shared by both test targets): a FIFO async semaphore with
  `max(1, activeProcessorCount − 1)` slots (2 on a 3-core runner, 9 here), leaving one core for everything else. A
  cancelled wait gives up its place without taking a slot.
- **`.runsRestic`**: a Swift Testing trait (`TestTrait`, recursive `SuiteTrait`, `TestScoping`). Each test case it
  covers holds a slot for its whole run, and runs with the task-local `ResticSlots.isHeld` set. A test never needs
  two slots, so the limit can't deadlock.
- **Time limits move into the trait.** Swift Testing counts time spent in a trait's scope against `.timeLimit`
  (checked 1 Dec 2026 with a probe: a scope that waited 70 s failed a 1-minute limit). With 2 slots, 86 queued
  tests ran out their limits before starting. So `.runsRestic` holds the test's limit itself, counted from when the
  test gets its slot (3 minutes, or `.runsRestic(timeLimit:)`), records "Time limit was exceeded" and cancels the
  test past it, and refuses a `.timeLimit` on the test or a suite above it. Suites that mixed restic tests with
  others under a suite-level `.timeLimit(.minutes(3))` give that limit to each of their other tests instead.
- **`RESTOREY_RESTIC_TEST_SLOTS`** overrides the number of slots, to reproduce a smaller machine locally.
- **The check**: `ResticBinary.require()` (agent tests, used by `RunnerFixture`) and `TestBinaries.requireRestic()`
  (core tests) throw "runs restic outside .runsRestic" when the slot isn't held. Every test that runs the vendored
  restic gets it through one of these, so a missing trait fails on its first run.
- Suites whose tests mostly run restic take the trait at suite level; mixed suites take it per test.

## Found on the way: a stand-in that could miss SIGINT

With 2 slots, `interruptHonouredBeforeTheGracePeriodIsNotKilled` failed in both full runs: its Perl stand-in for
restic was killed by the 10 s grace period's SIGKILL instead of exiting 130 on SIGINT. Alone it failed 1 run in 30
(0 in 30 on `main`, too few to tell apart). The child's signal mask was empty, and `ResticProcess` sent the SIGKILL
itself, so the SIGINT reached a process that didn't act on it. The likely cause is Perl's deferred signals: a
`%SIG` handler runs only between operations, so a SIGINT landing after `print "ready"` and before `sleep 1000`
enters the system call waits out the sleep. The test sends SIGINT the moment it reads "ready", straight into that
window, and load widens it. It was not reproduced on demand (no failures in 200 direct tries unloaded), so this is
the likely cause, not a proven one. Both stand-ins with that handler (`cancellingTheAwaitingTaskInterruptsAndWaitsForExit` too)
now install it unsafe (`POSIX::sigaction` with `safe(0)`, exiting with `POSIX::_exit(130)`), which runs it in the
signal handler itself and leaves no window; 40 runs of both, 0 failures. Real restic is Go, which handles signals
on a thread of its own, so the product is not affected.

## Found on the way: one look-up gate for every runner in the test process

CI on the change above (1 Dec 2026) failed one test in both runs: `aBackupThatMadeASnapshotRecordsItsBiggestAdditionsAndLogsOneLine`
found its "Files read whole" line, but not the measured wording. `FilesReadGate.shared` lets one look-up thread run in
the whole process (in the agent, so at most one can be stuck on a disk), and each runner's backups took it. A
backup's look-up thread holds the gate for as long as restic runs, so a neighbouring test's backup was refused and
logged "not measured". Now `RunnerDependencies.filesReadGate` carries the gate: `.shared` in the agent, as before,
and a gate of its own for each `RunnerFixture`. `aRunnersLookUpsDontWaitOnAnotherRunners` holds the shared gate and
checks that a fixture's backup still measures (it failed before the change).

## Tests

- `ResticSlots`: the limit holds (the next acquire waits until a release); waiters are served in order; a cancelled
  waiter leaves the count unchanged.
- The check: `requireRestic` throws outside the trait and returns inside it.
- The trait: a long wait for a slot doesn't count against the limit; a test past its limit is an issue and is
  cancelled; a throwing test releases its slot; `.timeLimit` alongside is refused.
- The whole suite locally with `RESTOREY_RESTIC_TEST_SLOTS=2`.
- CI on PR #5: green, with the fake-clock and wall-clock tests back under their bounds.
