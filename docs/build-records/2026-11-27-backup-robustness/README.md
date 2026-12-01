# Backup robustness (PR #5, merged 1 Dec 2026, f34d2b8)

The branch began with the 23 Nov 2026 backup robustness and speed review (worked from TODO.md, without a plan:
restic 0.20.0 and its patch, the run log's timings, usage and files-read lines, Beeper's logs as a default exclusion),
then ran two plans and fixed the test suite before merging.

- `marked-items-progress.md`: the ledger for `docs/superpowers/plans/2026-11-27-marked-items-in-restic.md` (restic
  skips items marked not for backup itself, `0.20.0-restorey.2`). Spec:
  `docs/superpowers/specs/2026-11-27-marked-items-in-restic-design.md`.
- `folder-listings-progress.md`: the ledger for `docs/superpowers/plans/2026-11-30-folder-listings-check.md` (a
  backup with unusually large folder listings is flagged; the restic cache's size in Diagnostics). Spec:
  `docs/superpowers/specs/2026-11-30-folder-listings-check-design.md`.
- The test-suite fix (1 Dec 2026) had no plan; its design and findings are in
  `docs/superpowers/specs/2026-12-01-restic-test-slots-design.md`.

## Rulings in the test-suite fix (1 Dec 2026)

- Ruling: `eventually`'s polling is left as it is, though the fix the owner approved named it — the measurement
  showed 118 concurrent restic processes, not the 1 ms polls, were the load — cost if wrong: a polling change later.
- Ruling: `.runsRestic` holds each restic test's time limit, counted from its turn, and refuses `.timeLimit` beside it
  — Swift Testing counts a scope's wait against `.timeLimit` (86 tests timed out queued with 2 slots) — cost if
  wrong: none found; the trait's own limit is tested.
- Ruling: suites that mixed restic tests with others under a suite-level `.timeLimit(.minutes(3))` give that limit to
  each other test instead — keeps every test's hang guard — cost if wrong: none.
- Ruling: the Perl stand-ins that exit 130 on SIGINT install the handler unsafe (`POSIX::sigaction`, `safe(0)`) — the
  likely cause of a missed SIGINT is Perl's deferred signals, though it wasn't reproduced on demand — cost if wrong:
  the test stays flaky and needs another look.
- Ruling: each `RunnerFixture` gets its own `FilesReadGate`; the agent keeps `.shared` — the shared gate let one
  test's backup refuse another's look-ups — cost if wrong: none for the agent (unchanged).
- Ruling (owner agreed, 1 Dec 2026): the run log's usage line is a lower bound ("at least …") or "wasn't measured"
  when restic exited before its summary's reading; the real-restic test checks that a complete figure is never 0
  rather than demanding a figure — cost if wrong: a figure is missing more often than expected under load.

## Deferred

- Test repositories with a low-cost key, so tests stop paying ~0.5 s of scrypt per restic command
  (`EarlierSnapshotsRunnerTests` is the run's ~450 s tail). TODO.md, suggested by 22 Dec 2026.
- The deferred minors in both ledgers (lines with "minor (deferred)") wait for the polish batch.
