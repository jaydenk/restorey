# Folder listings check: build ledger

Rebuilt on 1 Dec 2026 from the session transcript, because the working folder holding the ledger was deleted with its worktree. Each line is as it was appended at the time, in order, with repeats removed.

Task 1: dispatched (BASE 187d0de, implementer sonnet)
Task 1: implementer DONE_WITH_CONCERNS 3f9a88e (concerns: --verbose already level 2 so test uses makeInvocation unchanged; RunStateTests expects tree_blobs:0; StatusPathPurityTests allowlists CachePacks.swift — must stay off the status path, carry to T5). Reviewer dispatched (sonnet).
Task 1: review Approved with 2 Important (fileSize ?? 0 counts unreadable size as 0; lastPathComponent fallback can collide keys) → fix round 1 sent to implementer.
Task 1: minor (deferred): symlink at folder path pointing to a file gives empty not nil
Task 1: minor (deferred): anUnreadableFolderIsNil fails when run as root (skip if geteuid()==0)
Task 1: minor (deferred): no test for unreadable subfolder / non-regular entries ignored
Task 1: minor (deferred): resolvingSymlinksInPath per file (perf) — offered in fix round 1
Task 1: minor (deferred): StatusPathPurityTests allowlist for CachePacks only documents "off the status path"; T5 must keep it off
Trailers on 3f9a88e: none; TODO.md not added (checked).
Task 1: fix round 1 → bd05ef6; re-review dispatched (haiku)
Task 2: dispatched (BASE bd05ef6, sonnet). Ruling: run-state tests file is Config/RunStateTests.swift, not Runs/ — plan slip — cost: none.
Task 2: implementer DONE 4465353; >500 MB strict, ≥5× (matches 'over' / '≥ 5×' in Global Constraints)
Task 2: review Approved, no Critical/Important.
Task 2: minor (deferred): minimum check is >= 100 MB where constraint says "over 100 MB" (ListingsGrowth.swift:172) — final review to decide; spec says over
Task 2: minor (deferred): median 0 flags anything ≥100 MB with usual 0 — CARRY TO T4: "about N times the usual 0 bytes" must not divide by zero (use the no-median wording when usual == 0)
Task 2: minor (deferred): redundant custom Codable in ListingsGrowth
Task 2: minor (deferred): PlanRunHistory test doesn't assert repositoryID key omitted when nil
Task 2: complete (commits bd05ef6..4465353, review clean)
Task 3: dispatched (BASE 4465353, opus — integration)
Task 3: implementer DONE_WITH_CONCERNS d8f1197. After-listing/rule/log line moved inside runStep (run log closes there) — accepted. 7 existing tests adjusted for extra restic call / step order.
Ruling: read the repository ID after the backup in the same queue turn (with maintenance), not before it; measuring starts from the next backup — a pre-backup cat config could refuse another plan's pre-backup speed test (no Mac-wide limit), while post-backup restic commands (forget/prune/stats) already go to the network there — cost if wrong: each plan's first backup after install is unmeasured (one data point).
Task 3: review Approved; no Critical/Important. Reviewer Minor 4 (cache purged → parent tree packs re-downloaded → counted as stored → false flag) re-graded by effect to Important.
Ruling: a figure is nil when the cache's data folder was empty before the backup — covers a cleared/purged cache and first backups (never flagged anyway) — cost if wrong: a partial purge (rare; restic and macOS clear whole folders) can still mis-measure.
Task 3: fix round 1 sent: ID read after backup (ruling), revert 3 test pre-sets, recheck order tests, empty-before → nil + test, spec updated.
Task 3: minor (deferred): no once-per-episode latch on repeated cat config failures / cleared ID logging
Task 3: minor (deferred): backup-only listings param in general runStep (cosmetic)
CARRY TO T4: README must also mention the run-log line "Folder listings stored: …"
Task 3: fix round 1 → 75c7709; CI passed (ci-task3-fix1b.log). Flakes seen under load: twoBackupsOnAnUnmeasuredNetworkShareOneTest (pre-existing, in build/ci-unpatched.log) and aSelfRestartLogsTheRealPingBudget (once; cat config lengthens the turn) → add both to the flaky-tests ticket (due 8 Dec) in TODO.md.
Task 3: fix round 1/5 (4 addressed, 0 open; commits d8f1197..75c7709)
Task 3: minor (deferred): replaced repository + stale ID's cache folder missing/empty → empty-cache rule returns nil before the stale-ID check, so the ID is never forgotten and the check silently stops for that plan (safe: nil, nothing flagged). Cheap fix: when before was empty and the after-listing of the stored ID's folder is still empty with tree_blobs > 0, forget the ID. Final review to triage.
Task 3: complete (commits 4465353..75c7709, review clean)
Task 4: dispatched (BASE 75c7709, sonnet). Rulings carried: 61 not 60; usual==0 → no-median wording; README covers run-log line + first-measured-backup note.
Task 4: implementer DONE e261c0a
Task 4: review Approved, no Critical/Important.
Task 4: minor (deferred): long condition array literal PlanRunner+Policy.swift:137
Task 4: minor (deferred): flagged record ageing out of recent clears the alert silently (no carry-over like backupFailed) — add a doc comment at least
Task 4: minor (deferred): shrink+flagged History test checks relative order only
Task 4: minor (deferred): AlertContent locale defaults to .current; no non-AU locale test
Task 4: complete (commits 75c7709..e261c0a, review clean)
Task 5: dispatched (BASE e261c0a, sonnet). Ruling: a failed cache read keeps the previous measurement, never reports 0.
Task 5: implementer DONE_WITH_CONCERNS 12f2671; full ci.sh never completed (AgentCoreTests stalled ~0% CPU in SchedulerCoreTests/EarlierSnapshotsRunnerTests; claims same on stashed baseline). Load ~17 from mediaanalysisd/spotlightknowledged, no stray test/restic processes. Controller re-running ci.sh at 12f2671 (ci-head-controller.log); reviewer asked to check for an added deadlock.
Task 5: review Approved, no Critical/Important; deadlock check found no new await cycle (detached hand-off, meter has no await).
Task 5: minor (deferred): extra async pushStatus after each backup in tests (0 vs nil) may make push-counting tests timing-sensitive — watch CI
Task 5: minor (deferred): no wiring tests (status carries resticCacheBytes; push on change only; measure after commit)
Task 5: minor (deferred): synchronous directory walk on cooperative pool (other walks use own thread + deadline)
Task 5: review clean; completion pending controller CI at 12f2671.
Task 5: complete (commits e261c0a..12f2671, review clean; controller ci.sh at 12f2671: All CI checks passed — the implementer's stall was environmental)
Final review: dispatched (opus) over 8bea7f7..12f2671
Final review: With fixes. Important: I1 alert invisible in menu/Overview/icon; I2 check goes quiet after replaced repo + empty cache (deferred T3 minor, now fixed); I3 cache size measured before prune + hourly gate. Minors M1–M4 and T2/T4 items folded into the one fix wave (final-fix-brief.md).
Ruling: menu/Overview line text `Unusually large backups: see History`, warning severity — matches the notification title — cost if wrong: one string.
Ruling: also measure the cache once at agent launch, and never let the hourly gate skip the measurement after a turn with prune — the remedy the README gives must show in Diagnostics — cost if wrong: one extra directory walk per launch.
Ruling: T2 minimum made strictly > 100 MB to match the spec's "over" — cost if wrong: none in practice.
Final fix wave: dispatched (opus, FIX_BASE 12f2671)
Final fix wave: f4882cf, CI passed (run 2). Deviations: I2 ID re-read in same turn; I3 launch measurement at end of recover(); fixture waits cacheSizeMeasured().
Final fix wave: re-review Approved (all 9 addressed, no new Critical/Important).
