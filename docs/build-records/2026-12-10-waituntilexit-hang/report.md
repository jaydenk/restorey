# `waitUntilExit()` hang: report (10 Dec 2026)

## The symptom

CI run 48446197399 ran to the job's 45-minute limit. The test that never finished was
`NetworkQualityTests.aNonZeroExitIsReportedWithItsCode`: `NetworkQuality.run` against a stand-in script that prints
to stderr and exits 3 at once. The run's bound (25 seconds, then SIGKILL 10 seconds later) didn't end it, because the
script had already exited: there was nothing left to signal.

## The cause

`NetworkQuality.run` read the tool's stdout to end of file, then called `Process.waitUntilExit()`, both on
`DispatchQueue.global()`. Called on a background thread, `waitUntilExit()` sometimes never returns although the
process has exited (`isRunning` is false). Apple's documentation doesn't describe this; it was measured.

In the agent a stuck test was worse than a missing result: `SpeedTester.waitUntilIdle` never returned, so every backup
to a networked repository waited behind it (`PlanRunner+SpeedTests.swift` assumed a test always ends).

## The reproduction

`reproduce.swift.txt` has the same shape as `NetworkQuality.run` (stdout through a `Pipe`, `readDataToEndOfFile()`
then `waitUntilExit()` inside `DispatchQueue.global().async`, 32 at a time), running a script that exits at once.
A run that hasn't returned after 20 seconds is reported as stuck, with the step it is in. Build it with
`swiftc -O -swift-version 5` after renaming it to `main.swift`, and run it with the number of runs (`20000`).

- `waitUntilExit()`: 2 of 20,000 runs stuck forever in `waitUntilExit()`, with `isRunning == false`.
- The same harness waiting on `terminationHandler` instead (set before `run()`, signalling a semaphore): 40,000 runs,
  none stuck.

## The fix

`ProcessExit` (`RestoreyCore/Sources/RestoreyCore/Runs/ProcessExit.swift`) is now how Restorey waits for every process
it starts. `ProcessExit.run(process)` sets the process's `terminationHandler` and only then calls `run()`, so an exit
that comes at once is still seen; if `run()` throws, it clears the handler and rethrows (the process never started, so
the handler would never fire). The handler records the status and reason (Apple: the block is passed the task "to
determine if the task completed successfully"; `terminationReason` must not be read before the process has
terminated) and resumes every waiter. `ending` waits on a continuation, so no thread is blocked, and cancellation
doesn't end the wait, so the caller always learns the real exit. Apple names no queue for the handler; it touches only
a `Mutex` and continuations, so the queue doesn't matter.

- `NetworkQuality.run` still reads stdout to end of file on `DispatchQueue.global()`, then awaits
  `ProcessExit.ending` instead of `waitUntilExit()`. The bound, `terminate()` then SIGKILL after `killAfter`,
  cancellation (which still waits for the real exit) and the result for each ending are unchanged. No semaphore: the
  handler resumes a continuation.
- `ResticProcess` already waited on the handler (an `AsyncStream`, read in an unstructured task so cancellation didn't
  end it). It now uses `ProcessExit`, so there is one mechanism, not two.
- The test helper `Tool.run` (a copy in each test target's `Support/`) read both pipes on a dispatch queue and then
  called `waitUntilExit()`. It now starts the tool with `ProcessExit.run`, reads both pipes on dispatch queues of their
  own and awaits the exit. It was already `async`, so no caller changed.
- `ResticInvocationAcceptanceTests`, `HelperAuthorisationTests` and `EarlierSnapshotsRunnerTests` already waited on a
  termination handler set before `run()`; they mention `waitUntilExit()` only in comments, and are unchanged.

## Keeping it out

`ProcessExitGuardTests` scans every `.swift` file under `RestoreyCore/Sources`, `RestoreyCore/Tests`, `App`, `Agent`
and `AgentHostedTests`, outside comments (`StatusPathPurityTests.withoutComments`), and fails on any `waitUntilExit`.
Before the fix it failed on exactly the three files that called it (`NetworkQuality.swift` and the two `Tool.swift`
copies). `spike/Agent/ResticRunner.swift` still calls it: `spike/` is the platform spike's throwaway code, built by
nothing Restorey ships or tests, and isn't scanned.

## What was verified, and how

- `ProcessExitTests`: an exit's status, a death by SIGKILL, waiters before and after the exit, a process that can't
  start (throws, no handler left), and a cancelled waiter still getting the real exit.
- `NetworkQualityTests.manyRunsThatExitAtOnceAllReturn`: 400 runs of the real `NetworkQuality.run` against a stand-in
  that exits at once, 8 at a time, under a one-minute limit that fails the test rather than hanging it. 0.41–0.48 s on
  its own (three runs), 0.9–1.4 s beside other tests. A probabilistic guard, not proof: at the measured rate the old
  wait would have been caught about one time in 25.
- Stress run of the real `NetworkQuality.run` (a scratch executable linking `RestoreyCore`, not committed) against a
  script that writes to stderr and exits 3, 32 at a time, each run reported stuck after 20 seconds: 40,000 runs in
  40 s, none stuck, none with the wrong result.
- The package's main test target (`swift test`): 1,717 tests in 122 suites passed, with the one known issue.
- The app (`xcodebuild … -scheme Restorey -configuration Debug build`): built.

## Not verified

- Why `waitUntilExit()` loses the exit. It is Foundation's; the reproduction shows that it does, not why.
- That the termination handler can never lose an exit. 40,000 harness runs and 40,000 runs of the real code lost none;
  that is evidence, not proof.
- Which of the earlier CI time-outs, if any, were this bug: the three test files once suspected already used a
  termination handler, so only the `Tool.run` helper and the speed test were exposed.

## After the report (11 Dec 2026)

`NetworkQualityTests.manyRunsThatExitAtOnceAllReturn` took 0.4 s on the owner's Mac but 15.8 s beside the suite on
CI's runner, and `aRunPastTheBoundTimesOutAndIsKilled`, started in the same instant, missed its 8 s limit by 1.3 s
(PR 16). The 400-process test now runs only in `scripts/ci.sh`'s stand-alone step (RESTOREY_TIMING_TESTS=1), with the
backup tree's speed test.
