# Upload limit redesign: build ledger

Rebuilt on 1 Dec 2026 from the session transcript, because the working folder holding the ledger was deleted with its worktree. Each line is as it was appended at the time, in order, with repeats removed.

Task 1: dispatched (BASE 6631b19, implementer acd06b80a65f1ec12, sonnet)
Task 1: DONE_WITH_CONCERNS d86103d (concerns: Migrations test assertion moved to raw payload, Task 2 must convert; percent shows empty field until T8 — both expected)
Task 1: review approved (0 Critical/Important; minors: lossy decode of absent uploadLimit until T2, percent shows empty field until T8, test helper only MB). Controller full suite on d86103d: exit 0.
Task 1: complete (commits 6631b19..d86103d, review clean)
Task 2: dispatched (BASE d86103d)
Task 2: DONE 7a9e2c3 (full suite passed per report)
Task 2: review approved. Minors (for final): test comment "Chained from schema 2" wrong; non-Int uploadLimitKiB silently becomes none; README/test-header lines >120 cols. Carry: Task 6 must rewrite README config.json paragraph that still says single "upload limit … none by default".
Task 2: complete (commits d86103d..7a9e2c3, review clean)
Task 3: dispatched (BASE 7a9e2c3)
Task 3: DONE c0986fd (report short but RED/GREEN stated); review dispatched (opus)
Task 3: review Needs fixes — Important: (1) .none + stored window reports outsideWindow/changesAt outside the window; (2) Int(Double) traps on NaN/inf/huge bitsPerSecond.
Task 3: minor (deferred): nextChange can report a merged boundary where contains doesn't change, on DST-start day (03:00–02:00 or 02:15–02:45 windows)
Task 3: minor (deferred): `best!` force-unwrap in nextChange; use min()
Task 3: minor (deferred): no DST-end (repeated hour) test
Task 3: fix round 1 dispatched (resume implementer)
Task 3: fix round 1/5 (2 addressed, 0 open — none-with-window, non-finite measurement; commits c0986fd..7c1b32f)
Task 3: minor (deferred): dead `case .none:` in the resolution switch (needed for exhaustiveness)
Task 3: complete (commits 7a9e2c3..7c1b32f, review clean)
Task 4: dispatched (BASE 7c1b32f)
Task 4: DONE_WITH_CONCERNS 1c0d2b3 (full suite not clean under load 49-88: 2 known timing tests flaked, pass alone; bytesFallback dropped YAGNI — accepted ruling; matchKey shared)
Task 4: review approved (opus). Carry to T5: empty/whitespace Wi-Fi name → .wiFiUnknown in networkKey(for:wiFiName:). Carry to T6: caller times the test for the log's duration; upload-speeds.json load failure = no measurements, never blocks backups.
Task 4: minor (deferred): run finishing at the bound may report .timedOut (set didTimeOut only if still running)
Task 4: minor (deferred): cancellation/signal reported as .exited(15); no cancellation test
Task 4: minor (deferred): test-only bound/killAfter params are public
Task 4: minor (deferred): negative ul_bytes_transferred accepted
Task 4: minor (deferred): one unknown stored NetworkKey fails the whole upload-speeds.json decode
Task 5: DONE 1eb0a0d (full suite + Debug build after last change)
Task 5: review approved. Minor (deferred): nested ternary NWPath→interface in SystemObservers could be a helper.
Task 5: complete (commits 1c0d2b3..1eb0a0d, review clean)
Task 6: dispatched (BASE 1eb0a0d, opus — concurrency/integration)
Task 6: DONE_WITH_CONCERNS 4577aa1 (full suite 1255+402, Debug build ok)
Task 6: Ruling: refuse speed tests on constrained/expensive networks regardless of skipOnConstrainedNetwork — spec anti-goal "never on a constrained or expensive network" — cost if wrong: no test on a hotspot when the user allows hotspot backups (percentage then falls back to no limit there).
Task 6: Ruling: two-backups test asserts one speed test and both limits derived from it (19531 and its share 9765), not "same --limit-upload" — the plan's wording contradicted the unchanged P2-7 sharing rule — cost if wrong: none.
Task 6: Ruling: keep the existing privacy rule "A Release log never names the network" (README, Location permission) — the spec's log example was illustrative, not a decision to overturn it — Release logs say "Wi-Fi" (or the key's non-name label) instead of the name; Debug may name it; Settings UI still shows the name — cost if wrong: Release logs less specific; easy to relax. Enters the fix loop.
Task 6: carry to T7: Test now must go through PlanRunner.runSpeedTest (nil = a networked command is running), never SpeedTester.test directly.
Task 6: review (opus) Needs fixes — spec ❌/Important: pre-backup test ignores once-per-network-per-day (repeats after a failure). Plus controller ruling: Release logs must not name Wi-Fi (also flagged by automated security review). ⚠️ confirmed: README says name read "only on Wi-Fi when skip list non-empty" but Preflight reads it on any interface — reword README (doc accuracy), included in fix.
Task 6: minor (deferred): network key/window read before waits; can resolve against the old network if the Mac changes network during a test (bounded ~35 s)
Task 6: minor (deferred): run-log line after a failed pre-backup test says "not measured … yet" rather than "the test failed"
Task 6: minor (deferred): misleading "no network" text when speedTester is nil (tests only)
Task 6: minor (deferred): SpeedTestRefusal.check networkedCommandRunning param always false
Task 6: minor (deferred → carried to T8): windowText/rateText/dayText live in AgentCore; T8 should move them to RestoreyCore and share, not copy
Task 6: minor (deferred): callersWaiting test-only state in production actor
Task 6: minor (deferred): coverage gaps — pre-backup refusals, refused-because-command-running, non-backup networked command waiting
Task 6: minor (deferred): fixed 500 ms sleep in aNetworkedCommandWaitsForATestInFlight
Task 6: fix round 1 dispatched (resume implementer)
Task 6: fix round 1/5 (3 addressed, 0 open — pre-backup once/day, Release logs no Wi-Fi name, README name-read wording; commits 4577aa1..0dd621f)
Task 6: minor (deferred): no test of logName's Release wording (only compiled in Release); README/doc-comment lines over wrap width
Task 6: complete (commits 1eb0a0d..0dd621f, review clean)
Task 7: dispatched (BASE 0dd621f)
Task 7: DONE_WITH_CONCERNS 1fdf814 (RED partial: compile failure only; currentNetwork now also reads name for non-empty skip list on Wi-Fi — matches controller rule)
Task 7: review approved. ⚠️ PlanRunner is an actor — checked by controller.
Task 7: minor (deferred): README older "reads the Wi-Fi name just before a backup" sentence omits tick + Test now reads
Task 7: minor (deferred): README lists runUploadSpeedTest among calls "screens use" before any screen does (T8 will make it true)
Task 7: minor (deferred): status network/record stale until next tick/test start-end after a network change
Task 7: minor (deferred): speedTestBegan on a different network shows record nil while testing (flicker)
Task 7: minor (deferred): AgentService skippedWiFi log branch untested
Task 7: minor (deferred): pushStatusIfChanged ignores uploadSpeed; pushes only via noteUploadSpeed
Task 7: complete (commits 0dd621f..1fdf814, review clean)
Task 8: dispatched (BASE 1fdf814)
Task 8: DONE_WITH_CONCERNS 7f32fe8 (one commit; views built not seen; Now line reflects saved settings; ci.sh green)
Task 8: review (opus) Needs fixes — Important: (1) unit switch converts via rounded MB text, drifting/destroying stored KiB (100→102, 300→297, 3 KB refused) and marking dirty; (2) Mac-wide "more than 0 … Leave it empty for no limit" contradicts the form (empty is refused; None means no limit). ⚠️ statusCall feeds onStatus — checked by controller (AgentConnection.swift:253). ⚠️ Debug log naming Wi-Fi — allowed by the T6 ruling.
Task 8: minor (deferred): Now line reads saved settings while the form is dirty; add "updates when you save" like the schedule caption
Task 8: minor (deferred): Now line formats a fixed rate with speedText (one decimal) not rateText in the chosen unit
Task 8: minor (deferred): Test now refusal text never clears on network change
Task 8: minor (deferred): picker kind change applied in a Task, binding a tick late
Task 8: minor (deferred): Location waiting line shown twice (limit row and add row)
Task 8: minor (deferred): views not checked on screen (Task 9 live check covers)
Task 8: fix round 1 dispatched (resume implementer)
Task 8: fix round 1/5 (2 addressed, 1 open — NEW: stale ExactLimit kept across a failed conversion (empty/invalid text), applied to a different unit after retyping the old digits; commits 7f32fe8..a5a703a)
Task 8: fix round 2/5 (1 addressed, 0 open — unit-keyed ExactLimit, dropped on unconvertible switch; commits a5a703a..e86f40a)
Task 8: minor (deferred): clear→switch→switch back→retype original shows dirty though value equals saved
Task 8: complete (commits 1fdf814..e86f40a, review clean)
Final review: dispatched (opus) over the whole branch (its exact range was in a shell variable, not recorded)
Final review (opus): Ready with fixes — Important: unclamped conversion traps in macWideLimitLine and app speedLine. Minors: Now line vs log wording; Test now with a rate files under wiFiUnknown; corrupt-file log can name Wi-Fi via DecodingError path; percentNote full stop; "Not connected" before status; Calendar.current vs .autoupdatingCurrent (declined/no fix). Triage: T8 Now-line format, T6 failed-test log wording, T8 Now-line dirty — fix now; rest fine to defer.
Final: Ruling: regrade the corrupt-file log naming the Wi-Fi network from Minor to Important — it breaks the standing Release-log privacy rule — cost if wrong: none.
Final: Ruling: include the reviewer's cheap user-visible minors (wording, dirty Now line, failed-test log, Test now name read, full stop, nil-status text) in the single fix wave — each is visible to the owner and small — cost if wrong: a slightly larger fix diff.
Final: minor (deferred): Calendar.current in agent/NetworkPane vs .autoupdatingCurrent elsewhere (believed equivalent)
Final: fix wave dispatched (FIX_BASE e86f40a)
Final: fix wave DONE f85b5b3 (full suite 1291+413, ci.sh green; tests for 6 of 8 findings not seen failing first)
Final: fixed findings 1–8 — re-review (opus) ADDRESSED all 8, each test judged to fail on old code; commits e86f40a..f85b5b3; full suite 1291+413, ci.sh green.
Final: minor (deferred): pre-backup gate/testFailed check measurement == nil, not plausibility (only an edited file can hold an implausible value)
Final: minor (deferred): stale doc comment Agent/SystemObservers.swift:60-62 on when the name is read
Final: minor (deferred): status test lost "no network → network nil" and "refresh reads name 0 times" assertions
Final: minor (deferred): weak Now-line check in the implausible-speed test (.defaults)
Final: minor (deferred): log "measured" speed two decimals vs speed line one decimal
Task 9: live check on build 839 (23 Nov 2026) — schema 4→5 migration ok (none/MB, v4.bak kept); Test now 110 Mbit/s, 202 MB, 20.8 s, shown 13.2 MB/s; inside window: "Mac-wide upload limit 6.58 MB/s: 50% of 13.17 MB/s … inside 9:00 am–10:00 am every day", --limit-upload 6742; window changed mid-run: running restic kept 6742, not restarted; outside window: "Mac-wide upload limit none: outside 9:00 pm–10:00 pm every day", no --limit-upload; Now line "No limit" confirmed by owner. Location already authorised (no prompt to see).
Task 9: complete (owner-guided live check passed)
