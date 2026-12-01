# Marked items in restic (restorey.2): build ledger

Rebuilt on 1 Dec 2026 from the session transcript, because the working folder holding the ledger was deleted with its worktree. Each line is as it was appended at the time, in order, with repeats removed.

# SDD ledger — plan: docs/superpowers/plans/2026-11-27-marked-items-in-restic.md
Pre-flight: Task1→Task2 env names/formats (consistent); Task2→Task3 markedKeepFile/markedReportFile, keepFileData, reportedPaths (consistent). No conflicts.
Ruling: patch diffs are made against the verified restic-0.20.0.tar.gz in the scratchpad (restic-src) — spec names that source — cost if wrong: patch fails to apply, caught by fetch-binaries.
Task 1: dispatched (sonnet), BASE 8d74a2b
Task 1: implementer DONE_WITH_CONCERNS bb494cc (hex typo in plan fixed; -run 'Marked|TimeMachine'; ReadMarkedKeepFile export; Credits.rtf). Ruling: accept all four — plan typo / naming need, not scope creep — cost if wrong: none. Review dispatched (opus).
Task 1: review ✅ Approved, minors only. Deferred minors (final pass): (1) reject non-absolute keep entries with an error; (2) assert holder/other.txt kept in TestRejectMarked; (3) comment that report file is deliberately left open; (4) verify-bundle.sh comment should name RESTIC_BACKUP_SKIP_MARKED; (5) README wrap width; (6) warnf trailing newline — noted only.
Task 1: complete (commits 8d74a2b..bb494cc, review clean)
Task 2: dispatched (sonnet), BASE bb494cc
Task 2: implementer DONE_WITH_CONCERNS b97dedb; Step 5 comparison equal (only-old [], only-new []). Ruling: accept interim AgentCore + README left for Task 3 — Task 3 owns them — cost if wrong: branch not installable until Task 3 (it isn't installed anyway). Ruling: protection via clearing names for every op + visibleEnvironment — meets 'raw repo can't override'.
Task 2: review spec ✅; Important 1 (interim AgentCore records Spotlight count while restic skips nothing; writes unused .txt). Ruling: not fixed in Task 2 — Task 3 replaces this code and must take the count from the report and stop writing the .txt — cost if wrong: none shipped (branch not installed); Task 3 review must verify.
Deferred minors (final pass): (T2-1) keepFileData doc claims restic fails non-absolute entries — fix together with T1-(1) by making restic reject non-absolute keep entries; (T2-2) add the three names (+RESTIC_BACKUP_EXCLUDE_XATTR) to StorageForm.reservedEnvironmentNames.
Task 2: complete (commits bb494cc..b97dedb, 1 Important ruled to Task 3)
Task 3: dispatched (opus), BASE b97dedb
Task 3: implementer DONE 84db659, CI passed (before NUL-escape fix; marked suites rerun). Ruling: scanner double-reporting — root fix in the restic patch (scanner gets a reject func without the report) in the final pass, then drop reportedPaths de-dup or keep as harmless — cost if wrong: duplicate counts on first backups.
Task 3: review ✅ Approved, minors: (T3-1) no test for ~ shortening/skippedLogLine; (T3-2) no test for winding-down removal; (T3-3) no test for unreadable report; (T3-4) cosmetic log ordering.
Task 3: complete (commits b97dedb..84db659, review clean)
Final review: Ready after fixes (Important 1 scanner double-report; minors 1-6). Ruling: fix all incl. Minor 2 buffer and optional T1-2/T3-1 tests in one wave — cheap, in scope. Left per reviewer triage: T1-3, T1-5, T1-6, T3-2, T3-4. Fix wave dispatched (opus), FIX_BASE $(git rev-parse --short HEAD)
Fix wave: DONE e0594ad 30092f1 bd41e41 1ecc118, CI passed. Ruling: a relative backUpAnyway entry fails the backup loudly (spec: malformed keep file fails) rather than silently dropping — cost if wrong: a hand-edited plan's backups fail until fixed. Ruling: mark value ≥64 bytes = not marked (backed up, safe direction).
Re-review: Clean. Residual minors: design §5 Lgetxattr wording — fixed by controller 8bea7f7; Ruling: Plan.validationErrors should refuse relative backUpAnyway entries — parked as TODO ticket due 11 Dec 2026 — cost if wrong: only a hand-edited plan.json can hold one; its backups fail with a message naming the entry.
