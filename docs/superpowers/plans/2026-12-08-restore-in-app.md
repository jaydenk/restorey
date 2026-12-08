# Restore from the App Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The Restore Files window restores a chosen backup, whole or one folder or file, into a new folder in Downloads, with progress, Cancel and a list of what failed.

**Architecture:** The background agent runs `restic restore --json` as a recorded step in the repository's queue. A restore is registered beside the plan's backup run (its own handle and state entry), so backups and restores don't cancel each other. Progress rides the pushed status as a new optional field; the ending is kept in the plan's history. The window's logic is a pure type in `RestoreyCore`, with thin SwiftUI on top.

**Tech Stack:** Swift 6.4, Swift Testing, SwiftUI/AppKit, XPC (`AgentXPC`, `XPCCoding`), restic 0.20.0 (`vendor/restic`).

**Spec:** `docs/superpowers/specs/2026-12-08-restore-in-app-design.md`

## Global Constraints

- Australian English in every sentence shown. Times stored and sent in UTC, shown in local time.
- No secret enters the app's process for a restore; nothing prompts for Touch ID except revealing or copying a secret in the commands.
- restic is asked exactly: everything `restore <id> --target <dir> --json`; one item at `/a/b/name` `restore <id>:/a/b --target <dir> --include /<escaped name> --json`. Never `--delete`, `--overwrite`, `--verify`.
- `<id>` passes `SnapshotEntry.isValidID` (64 lower-case hex). A path is absolute, has no empty, `.` or `..` part and no trailing slash; `/` means everything.
- The destination is chosen by the agent: `~/Downloads/Restored <name> <date> at <HH.mm>`, with ` 2`, ` 3` … when taken; `/` and `:` in `<name>` become `-`.
- Restoring is a new optional field on `PlanStatus`, never a new `PlanPhase` case (0.1.0's app throws on an unknown phase). `ResticOperation.restore` follows the enum's existing rule: an unknown type drops the record.
- A restore never sets a plan's stopped reason, raises no alert condition and sends no check-in ping.
- Tests: from `RestoreyCore/`, `swift test --filter "<Suites>" 2>&1 | /usr/bin/grep -a -E "error:|recorded an issue|Test run"`. Real-restic suites use `@Suite(.runsRestic, .serialized)` and `RunnerFixture.make(origin:…)`.
- Commits carry no Co-Authored-By, session link or generated-by footer. `TODO.md` is never added.

## Review Focus

1. A restore asked for while the plan's backup is waiting or running, then Cancel Backup: the restore must still run. (Task 4 test.)
2. A path whose name holds `*`, `?`, `[`, `\`, a space or non-ASCII restores exactly that item and no sibling. (Task 1 acceptance test, Task 4 fixture test.)
3. The agent killed mid-restore: on the next start the record is interrupted and the folder is marked `(incomplete)`. (Task 4 test.)
4. Deleting the plan during its restore stops the restore and the delete completes. (Task 4 test.)
5. A status carrying a restore decoded by a build that doesn't know the field; a history carrying `lastRestore` likewise. (Task 3 tests.)

## Rulings made while planning

- The folder name's date is the backup's time as the app's list gave it, sent in the request (the agent doesn't hold it).
- The design says the window "now opens without Touch ID". It already does: only revealing or copying a secret asks. So the commands move under a disclosure and their model is untouched.
- restic's restore `status` and `summary` lines differ from a backup's (`files_restored`, `bytes_restored`; an all-zero summary is bare `{"message_type":"summary"}`), so they get their own message cases; a bare summary stays `.unparseable` and "no restore summary" reads as nothing restored.

---

### Task 1: The restore request and what restic is asked

**Files:**
- Create: `RestoreyCore/Sources/RestoreyCore/Restic/RestoreSelection.swift`
- Modify: `RestoreyCore/Sources/RestoreyCore/Restic/ResticInvocation.swift` (`ResticOperation`, `ResticContext`, `makeInvocation`), `RestoreyCore/Sources/RestoreyCore/App/HistoryPresentation.swift` (the two operation switches), any other exhaustive switch the compiler names
- Test: `RestoreyCore/Tests/RestoreyCoreTests/Restic/RestoreSelectionTests.swift`, additions to the existing invocation tests and `ResticInvocationAcceptanceTests`

**Interfaces:**
- Produces:
  - `public struct RestoreSelection: Codable, Sendable, Equatable { public let snapshotID: String; public let path: String? }` with `public init?(snapshotID: String, path: String?)` (nil for an invalid ID or path; `"/"` and `nil` both store `nil`), `public var itemName: String?` (last component), `var subfolder: String?` (parent; `/` for a top-level item), `var includePattern: String?` (`/` + name with `\ * ? [` each prefixed by `\`).
  - `ResticOperation.restore(RestoreSelection)`; JSON `{"type":"restore","snapshotID":"…","path":"…"}`; `logSlug` `"restore"`.
  - `ResticContext.restoreTarget: URL?` (default nil). `makeInvocation(.restore, …)` traps in debug and builds nothing useful without it; the runner always sets it.
  - `HistoryPresentation`: title `"Restore"`, outcome text `"Restored <name>"` / `"Restored everything"`.

- [ ] **Step 1: Write failing tests** in `RestoreSelectionTests`:
  - `init` refuses: ID `"latest"`, 63 hex, upper-case hex; paths `"a/b"`, `"/a/../b"`, `"/a/./b"`, `"/a//b"`, `"/a/"`, `""`.
  - `"/"` and nil → `path == nil`, `includePattern == nil`.
  - `"/Users/k/Documents/FabFilter"` → subfolder `"/Users/k/Documents"`, pattern `"/FabFilter"`; `"/Volumes"` → subfolder `"/"`, pattern `"/Volumes"`.
  - `"/a/we[i]rd *?\\ name é"` → pattern `"/we\\[i]rd \\*\\?\\\\ name é"`.
  - Codable round trip; `ResticOperation` decodes `{"type":"restore",…}` and encodes it back identically.
  - Invocation: everything → arguments end `["restore", id, "--target", target.path, "--json"]` preceded by the common flags the other operations get; one item → `["restore", "\(id):/Users/k/Documents", "--target", …, "--include", "/FabFilter", "--json"]`; no `--host`, `--delete`, `--overwrite`, `--verify` anywhere.
- [ ] **Step 2: Run** `swift test --filter "RestoreSelectionTests|ResticInvocation"` — Expected: compile errors naming `RestoreSelection`.
- [ ] **Step 3: Implement** the type, the operation case and the invocation. Follow how `.forgetSnapshots` places its flags relative to the common ones.
- [ ] **Step 4: Add the acceptance test** (`.runsRestic`): in a fixture repository holding `d/we[i]rd *?.txt`, `d/weird.txt` and `d/sub/x`, the built invocation for `…/d/we[i]rd *?.txt` restores that file alone to `<target>/we[i]rd *?.txt`; for `…/d/sub` restores `<target>/sub/x`; for everything restores `<target>/<full path>/d/…`.
- [ ] **Step 5: Run** the same filter plus `ResticInvocationAcceptanceTests` — Expected: `Test run with … passed`.
- [ ] **Step 6: Commit** `Restore: the selection type and restic's restore invocation`.

### Task 2: Reading restic's restore output

**Files:**
- Modify: `RestoreyCore/Sources/RestoreyCore/Restic/ResticMessage.swift`, `ResticProcess.swift` (`ResticTermination`, where the summary is captured), every exhaustive switch over `ResticMessage` (`StepLog.lines`, collectors)
- Create: `RestoreyCore/Tests/RestoreyCoreTests/Fixtures/restore.ndjson`, `restore-failed.stderr.ndjson` (captured from `vendor/restic` against a scratch repository: a clean restore; one with a pack removed)
- Test: additions to the `ResticMessage` parser tests and `ResticProcess` tests

**Interfaces:**
- Produces:
  - `public struct RestoreStatus: Codable, Sendable, Equatable { percentDone: Double; totalFiles, filesRestored, totalBytes, bytesRestored: Int; secondsElapsed: Int? }` (missing keys read 0).
  - `public struct RestoreSummary: Codable, Sendable, Equatable { totalFiles, filesRestored, filesSkipped, totalBytes, bytesRestored: Int }`.
  - `ResticMessage.restoreStatus(RestoreStatus)`, `.restoreSummary(RestoreSummary)`. A `status` is a restore's when it has `files_restored` or `bytes_restored`; a `summary` is a restore's when it has `files_restored` or `total_files` and no backup marker. A bare summary stays `.unparseable`.
  - `ResticTermination.restoreSummary: RestoreSummary?` (default nil).
  - `StepLog.lines(for:operation:)`: a restore summary logs `Restored <n> of <m> items, <bytes>`; restore statuses log nothing.

- [ ] **Step 1: Capture the fixtures** with `vendor/restic` in the scratchpad (password via `RESTIC_PASSWORD=test`, a throwaway local repository), keeping stdout and stderr lines as written.
- [ ] **Step 2: Write failing tests:** each fixture line parses to the expected case with the fixture's numbers; a backup `status` and `summary` (existing fixtures) still parse as before; `{"message_type":"summary"}` is `.unparseable`; `ResticProcess` running a stub that prints `restore.ndjson` ends with `restoreSummary` set and `summary == nil`.
- [ ] **Step 3: Run** the parser and process suites — Expected: compile errors naming `RestoreStatus`.
- [ ] **Step 4: Implement.**
- [ ] **Step 5: Run** — Expected: passed, including every pre-existing parser test.
- [ ] **Step 6: Commit** `Restore: parse restic's restore status and summary`.

### Task 3: Messages, the ending and the destination's name

**Files:**
- Create: `RestoreyCore/Sources/RestoreyCore/Restic/RestoreEnding.swift`, `RestoreyCore/Sources/RestoreyCore/Restic/RestoreDestination.swift`
- Modify: `RestoreyCore/Sources/RestoreyCore/XPC/Messages.swift` (`PlanStatus`), `RestoreyCore/Sources/RestoreyCore/Restic/RunOutcome.swift` (`PlanRunHistory`)
- Test: `RestoreyCore/Tests/RestoreyCoreTests/Restic/RestoreEndingTests.swift`, `RestoreDestinationTests.swift`, additions to `MessagesTests`, `RunStateTests`

**Interfaces:**
- Consumes: `RestoreSelection` (Task 1), `RestoreStatus`, `RestoreSummary` (Task 2).
- Produces:
  - `public struct RestoreRequest: Codable, Sendable, Equatable { planID: UUID; selection: RestoreSelection; snapshotTime: Date }`. The time comes from the app's list, since the agent doesn't hold it; it is used only in the folder's name and the report, so a wrong value can mislabel a folder and nothing else.
  - `public struct RestoreFailedItem: Codable, Sendable, Equatable { path: String; message: String }`.
  - `public enum RestoreEnding: Codable, Sendable, Equatable { case restored(items: Int, bytes: Int), nothingThere, withFailures(items: Int, failed: [RestoreFailedItem], more: Int), cancelled, interrupted, failed(String) }`; `var keepsFolder: Bool` (false for `.nothingThere` and for `.failed`), `var marksIncomplete: Bool` (`withFailures`, `cancelled`, `interrupted`).
  - `public struct RestoreReport: Codable, Sendable, Equatable { selection: RestoreSelection; snapshotTime: Date; destination: String?; startedAt: Date; endedAt: Date; ending: RestoreEnding }` (`destination` is the folder's final path, nil when removed).
  - `public struct RestoreState: Codable, Sendable, Equatable { selection: RestoreSelection; startedAt: Date; waiting: Bool; progress: RestoreStatus? }`.
  - `PlanStatus.restore: RestoreState?` and `PlanStatus.lastRestore: RestoreReport?`, both `decodeIfPresent`; `PlanRunHistory.lastRestore: RestoreReport?` and `PlanRunHistory.runningRestoreDestination: String?`, both `decodeIfPresent`.
  - `RestoreEnding.read(outcome: RunOutcome, summary: RestoreSummary?, errors: [ResticItemError], droppedErrors: Int, exitErrorMessage: String?, selection: RestoreSelection, stoppedSentence: String) -> RestoreEnding`:
    - `.cancelled` → `.cancelled`; `.paused`, `.interrupted` and any other stop → `.interrupted`.
    - errors non-empty → `.withFailures`: distinct by `item`, first message each, path = subfolder joined with the item (`/d/one` under `/a/b` → `/a/b/d/one`), at most `RestoreEnding.failedItemLimit = 200`, `more` = distinct beyond it plus `droppedErrors`.
    - `.success` with `(summary?.filesRestored ?? 0) > 0` → `.restored`; `.success` otherwise → `.nothingThere`.
    - `.failed` whose exit message contains `not found` or `not a directory` after `path ` → `.nothingThere`.
    - anything else → `.failed(stoppedSentence)`.
  - `RestoreDestination.name(for: RestoreSelection, planName: String, snapshotTime: Date, calendar: Calendar, locale: Locale) -> String` (`Restored FabFilter 7 Dec 2026 at 09.51`), `RestoreDestination.unused(_ name: String, in directory: URL, exists: (URL) -> Bool) -> URL`, `RestoreDestination.incomplete(_ url: URL, exists: (URL) -> Bool) -> URL` (appends ` (incomplete)`, then ` 2` … when taken).

- [ ] **Step 1: Write failing tests:** one per `read` rule above, using restic's real messages from Task 2's fixtures (`path d/missing: not found`, `… not a directory`, `Fatal: There were 9 errors`); nine error lines for two items give two failed items with full paths; 201 distinct items give 200 and `more == 1`. Names: en_AU gives `Restored FabFilter 7 Dec 2026 at 09.51`; plan name `A/B: C` gives `Restored A-B- C …`; `unused` returns ` 2` then ` 3`. `PlanStatus` and `PlanRunHistory` JSON without the new keys decode with nil; with them round-trip; a `PlanStatus` JSON carrying `restore` decodes through a copy of the type's old `CodingKeys` (a private test struct with only the pre-existing keys).
- [ ] **Step 2: Run** `swift test --filter "RestoreEndingTests|RestoreDestinationTests|MessagesTests|RunStateTests"` — Expected: compile errors.
- [ ] **Step 3: Implement.** The date uses `DisplayFormat.dateAndTime`'s parts with the time's `:` replaced by `.`.
- [ ] **Step 4: Run** — Expected: passed.
- [ ] **Step 5: Commit** `Restore: the request, state, ending and destination name`.

### Task 4: The agent runs it

**Files:**
- Create: `RestoreyCore/Sources/AgentCore/PlanRunner+Restore.swift`
- Modify: `PlanRunner.swift` (`restoreHandles: [UUID: RunHandle]`), `PlanRunner+Interrupts.swift` (`interruptAll` includes them; `interrupt`/`cancel` don't), `PlanRunner+Recovery.swift`, `PlanRunner+Steps.swift` (a restore feed, `context.restoreTarget`), `AgentState.swift` + `AgentState+Lifecycle.swift` + `AgentState+SystemStop.swift` + `AgentState+Status.swift` + `AgentState+Plans.swift` + `AgentState+Runs.swift` + `AgentState+Events.swift`, `RunnerDependencies.swift` (`downloadsDirectory: URL`), `RestoreyCore/Sources/RestoreyCore/XPC/AgentProtocol.swift`, `Agent/AgentService.swift`, `Agent/main.swift`, `App/AgentConnection.swift`
- Test: `RestoreyCore/Tests/AgentCoreTests/RestoreRunnerTests.swift`, additions to `AgentStateTests`, `SystemStopTests`

**Interfaces:**
- Consumes: Tasks 1–3.
- Produces:
  - `PlanRunner.startRestore(_ request: RestoreRequest) async throws` — validates, registers, returns once the restore is waiting; the work runs in a task. Refused: draining, unknown plan, plan being deleted, plan already restoring (`AgentError.operationFailed("<name> is already restoring files.")`), a snapshot the plan's list doesn't hold is not checked here (restic says so).
  - `PlanRunner.cancelRestore(planID: UUID) async -> Bool`, `PlanRunner.waitForRestore(planID: UUID) async -> RestoreReport?` (tests), `PlanRunner.stopRestore(planID:)` (delete).
  - `AgentState.beginRestore(planID:selection:)`, `restoreStarted(planID:)` (waiting → running), `updateRestore(planID:progress:)` (throttled as `updateRun`), `endRestore(planID:report:)` (stores `history.lastRestore`, clears `runningRestoreDestination`, pushes, posts the notification when no app connection has the window: always posts in this stage, the app removes it when the window is key), `restoring: [UUID: RestoreState]` counted in `isIdle`; `status()` fills `PlanStatus.restore` and `.lastRestore`; `deletePlan` stops and waits for a restore as it does a measurement.
  - `AgentState.startRestore(_:)`, `cancelRestore(_:)`; `AgentXPC.restore(_ request: Data, withReply:)`, `cancelRestore(_ planID: String, withReply:)`; `AgentConnection.restore(_ request: RestoreRequest) async -> Result<AgentStatus, AgentConnectionError>` and `cancelRestore(_ planID: UUID)`, each replying with the status (default timeout).
  - Flow inside the repository's queue turn: skip if the handle was asked to stop while waiting (`.cancelled`, no folder made); `restoreStarted`; create the destination (`RestoreDestination.unused`, `createDirectory`, mode 0700), write `runningRestoreDestination`; `runStep(.restore(selection), trigger: .manual, session:, handle:, progress: true)` with `context.restoreTarget`; `RestoreEnding.read`; remove an unkept folder, rename a marked one; `commit(record, plan:)` with no `stoppedReason`; `endRestore`.
  - The pre-run conditions (`SystemConditions`) are not consulted. `requireRunnable` already allows a stopped plan.

- [ ] **Step 1: Write failing tests** in `RestoreRunnerTests` (`.runsRestic`, `RunnerFixture`, a temporary `downloadsDirectory`):
  - one folder: after `waitForRestore`, ending `.restored`, `<downloads>/Restored <name> …/<name>/…` equals the source (recursive compare), `history.lastRestore` set, one `.restore` record with a log, `status().plans[0].restore == nil`, `activeAlerts` empty, no ping queued, the plan's `stoppedReason` nil.
  - everything: files at full paths under the folder.
  - the Task 1 odd-name file restores alone.
  - missing last part, missing parent, path through a file: `.nothingThere`, no folder left.
  - a pack file removed from the repository: `.withFailures`, each failed file once by full path, folder ends ` (incomplete)`.
  - existing destination name: second restore lands in `… 2`.
  - during the plan's backup (hold the queue with the fixture's gate): `status().plans[0].restore?.waiting == true`; `cancel(planID:)` (Cancel Backup) leaves the restore to run to `.restored`; in a second test `pause` likewise.
  - `cancelRestore` while waiting: `.cancelled`, no folder; while running (fixture's slow backend or a large file with `--limit-download` not available: use the gate on the helper's password answer to hold restic, then cancel): `.cancelled`, folder ` (incomplete)` or absent.
  - second `startRestore` for the plan: refused with the sentence. While draining: `AgentError.draining`.
  - wrong password (fixture's password override): ending `.failed`, plan not stopped.
  - a plan with `stoppedReason` set restores.
  - recovery: history left with `runningRecord` for `.restore` and `runningRestoreDestination` pointing at a folder → after `recover()` the record is `.interrupted`, `lastRestore.ending == .interrupted`, the folder is renamed ` (incomplete)`, and no unlock-related ping is sent.
  - `deletePlan` during a held restore completes and the restore ends.
  - `drain` waits while a restore runs (`SystemStopTests`), and `interruptAll(.systemStop, …)` reaches it.
- [ ] **Step 2: Run** `swift test --filter "RestoreRunnerTests"` — Expected: compile errors naming `startRestore`.
- [ ] **Step 3: Implement** runner, state, protocol, service and connection. `AgentService` logs the plan ID and whether a path was given, never the path.
- [ ] **Step 4: Run** `swift test --filter "RestoreRunnerTests|AgentStateTests|SystemStopTests|PlanRunnerTests|SnapshotListRunnerTests|EarlierSnapshotsRunnerTests"` — Expected: passed.
- [ ] **Step 5: Build the app targets** (`xcodegen generate && xcodebuild -scheme RestoreyDev -configuration Debug build | /usr/bin/grep -a -E "error:|BUILD"`) — Expected: `BUILD SUCCEEDED`.
- [ ] **Step 6: Commit** `Restore: the agent restores into a new folder in Downloads`.

### Task 5: The window, the menu and History

**Files:**
- Create: `RestoreyCore/Sources/RestoreyCore/App/RestoreForm.swift`
- Modify: `App/RestoreFilesModel.swift`, `App/RestoreFilesView.swift`, `RestoreyCore/Sources/RestoreyCore/App/MenuPresentation.swift` (or the file `MenuPresentationTests` covers), `App/StatusItemController.swift`/`MenuBuilder.swift` as that presentation requires
- Test: `RestoreyCore/Tests/RestoreyCoreTests/App/RestoreFormTests.swift`, additions to `MenuPresentationTests`, `HistoryPresentationTests`

**Interfaces:**
- Consumes: `SnapshotEntry` (existing), `RestoreSelection`, `RestoreState`, `RestoreReport`, `RestoreEnding`.
- Produces `public struct RestoreForm: Sendable, Equatable`:
  - `enum What { case everything, item }`; `var what: What`, `var path: String`.
  - `func selection(for snapshot: SnapshotEntry?) -> Result<RestoreSelection, Problem>` with `Problem` sentences: no backup chosen; path empty; `Enter the full path, starting with /`; `This backup doesn’t hold that folder. It holds <folders>.` (the path must equal or sit under one of `snapshot.paths`, compared by component).
  - `static func progressText(_ state: RestoreState, backupRunning: Bool) -> String` (`Waiting for the backup to finish…`, `Starting…`, `1,204 of 4,646 items, 9.8 MB of 22 MB`), `static func fraction(_:) -> Double?`.
  - `static func endingText(_ report: RestoreReport, …) -> (title: String, detail: String?, severity: Severity)`: `Restored 4,646 items to Downloads`; `Restored 4,634 items; 12 couldn’t be restored` (+ `and <n> more`); `Nothing at that path in this backup. Check the path’s capitals and spelling.`; `Restore cancelled. What had arrived is in “<folder>”.`; `The restore was interrupted. …`; the failure sentence.
  - `static func menuLine(_ state: RestoreState) -> String` (`Restoring files, 42%` / `Waiting to restore files`).
- `RestoreFilesModel`: `form: RestoreForm`, `restoreState`/`lastReport` from the supervisor's status for the plan shown, `canRestore`, `restore() async`, `cancelRestore() async`, `choose(url:)` (fills `path` with the URL's path, no link resolving), `showInFinder()`, `commandsShown: Bool`.
- `RestoreFilesView`: the layout in the design; the existing commands section inside a `DisclosureGroup("Show restic Commands")`; Choose… is an `NSOpenPanel` allowing files and folders; failed items in a scrolling list, each with an accessibility label of path and message.
- An agent that doesn't know `restore` answers with an XPC error: the model shows `Restart Restorey to restore from the app.`

- [ ] **Step 1: Write failing tests** for every sentence and rule above, plus: `/Users/k/Doc` is not under `/Users/k/Documents`; `/Users/k` itself is allowed for a backup of `/Users/k`; `what == .everything` ignores `path`; the menu line; History's row for a `.restore` record of each outcome.
- [ ] **Step 2: Run** `swift test --filter "RestoreFormTests|MenuPresentationTests|HistoryPresentationTests"` — Expected: compile errors.
- [ ] **Step 3: Implement** `RestoreForm`, then the model and view.
- [ ] **Step 4: Run** the filter — Expected: passed. Build as in Task 4 Step 5 — Expected: `BUILD SUCCEEDED`.
- [ ] **Step 5: Commit** `Restore Files restores from the app; the commands move under a disclosure`.

### Task 6: Documents and the full check

**Files:**
- Modify: `README.md` (Restore Files; what a restore touches and doesn't; "Restoring without Restorey" keeps the commands), `docs/superpowers/specs/2026-11-12-restorey-v0.1-ui-design.md` §5, `CHANGELOG.md` (`[Unreleased]` → Added; Changed for the commands' new place), `docs/release-checklist.md` step 4 (restore from the window, then compare)

- [ ] **Step 1: Write the documents.**
- [ ] **Step 2: Run** `scripts/ci.sh 2>&1 | tail -5` — Expected: `==> All CI checks passed`.
- [ ] **Step 3: Commit** `README, UI design note, changelog and release checklist: restore from the app`.
