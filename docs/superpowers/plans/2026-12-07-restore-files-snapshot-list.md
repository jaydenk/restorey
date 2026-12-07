# Restore Files Snapshot List Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The Restore Files window lists the plan's snapshots by date and time, and its restore commands restore the one chosen.

**Architecture:** The agent gains one read-only request, `listSnapshots`, which runs `restic snapshots --json --host=<label>` in the repository's queue and replies with validated entries, each classed by who made it. `RestoreCommands.make` takes an optional chosen snapshot. The window's list logic (state, default selection, row text) lives in `RestoreyCore` where it is tested; `RestoreFilesModel` and `RestoreFilesView` only hold and draw it.

**Tech Stack:** Swift 6.4, SwiftUI, XPC (`AgentXPC`), Swift Testing, restic 0.20.0 (vendored), XcodeGen.

**Spec:** `docs/superpowers/specs/2026-12-07-restore-files-snapshot-list-design.md`

## Global Constraints

- Branch `restore-files-snapshot-list`. Test first: every production change follows a test seen to fail for the right reason.
- Australian English in every sentence shown. Times are `Date` (UTC) in types and on the wire; local time only in display text.
- A snapshot ID reaches a command only if it is exactly 64 characters of `0-9a-f`. Anything else is dropped by the agent and never sent.
- Without a chosen snapshot, `RestoreCommands.make` returns exactly today's three commands, text for text. The recovery kit (`RecoveryKitDocument.make`) keeps calling it that way; its digest is untouched.
- The list request reads no secret and must not prompt for Touch ID.
- An older agent doesn't know the request: the call fails and the window shows today's commands with a sentence.
- No attribution lines in commits. `TODO.md` is updated as tasks finish and never added to git.
- Run package tests from `RestoreyCore/` with `swift test --filter <Suite>`; pipe through `grep -E "error|recorded an issue|Test run"` (a compile failure prints thousands of characters). Before the final commit of each task that touches `App/` or `Agent/`, and at the end, run `scripts/ci.sh`.
- README, the UI design note and `CHANGELOG.md` (the `[Unreleased]` section; add it above `[0.1.0]` if the branch lacks it) change with the code that makes them true.

## Review Focus

1. A snapshot ID that isn't 64 lower-case hex characters (upper case, a short ID, a quote, a newline): never in a reply or a command. Task 1 tests the parser; Task 2 tests `make` refusing one.
2. restic prints nothing, or `[]`, for a host with no snapshots: an empty list, not a failure. Task 1 and Task 3.
3. The plan is changed in the window while a list is still being fetched: the late list is thrown away, never shown under the other plan. Task 4's state tests, Task 5's model.
4. A snapshot with no `time`, or one that doesn't parse: dropped and counted, not shown at 1 January 1970. Task 1.
5. Two snapshots in the same minute (the development and release builds): both rows show, distinguishable by the last column, and selection is by ID, not by row text. Task 4.

---

### Task 1: Snapshot entries and their parser

**Files:**
- Modify: `RestoreyCore/Sources/RestoreyCore/XPC/Messages.swift` (after `ResticCommandReply`)
- Modify: `RestoreyCore/Sources/AgentCore/SnapshotListing.swift`
- Create: `RestoreyCore/Tests/AgentCoreTests/SnapshotListingTests.swift`
- Modify: `RestoreyCore/Tests/RestoreyCoreTests/XPC/MessagesTests.swift`

**Interfaces:**
- Produces, in `Messages.swift`:

```swift
/// Who made a snapshot, as the Restore Files list says it.
public enum SnapshotOrigin: String, Codable, Sendable, Equatable { case thisPlan, beforeThisPlan, other }

public struct SnapshotEntry: Codable, Sendable, Equatable, Identifiable {
    public var id: String          // restic's full ID, 64 lower-case hex
    public var time: Date
    public var paths: [String]
    public var origin: SnapshotOrigin
    public init(id: String, time: Date, paths: [String], origin: SnapshotOrigin)
    /// Exactly 64 characters of 0-9 and a-f, by Unicode scalar.
    public static func isValidID(_ id: String) -> Bool
}

/// `listSnapshots`' reply: newest first.
public struct SnapshotListReply: Codable, Sendable, Equatable {
    public var entries: [SnapshotEntry]
    public init(entries: [SnapshotEntry])
}
```

- Produces, in `SnapshotListing`: `Entry` gains `id: String` and `tags: [String]?`, and `time`, `hostname`, `paths` stay as they are for `report(from:hostLabel:)`.

```swift
/// The listing's snapshots for the Restore Files list, newest first, and how many were left out (an ID that isn't
/// valid, or a time that doesn't parse). Throws when `line` isn't a listing.
static func entries(from line: String, plan: Plan) throws -> (entries: [SnapshotEntry], dropped: Int)
```

Origin: `.thisPlan` when `tags` holds `restorey:<plan.id.uuidString>`; else `.beforeThisPlan` when no tag starts with `restorey:` and `plan.adoptedAt` is set and the snapshot's time is no later than it; else `.other`.

- [ ] **Step 1: Write the failing tests** in `SnapshotListingTests` (`@testable import AgentCore`), over literal JSON lines:
  - `entriesAreNewestFirstWithTheirOrigin`: four snapshots (this plan's tag; another plan's `restorey:` tag; untagged before `adoptedAt`; untagged after it) → IDs in descending time, origins `.thisPlan`, `.other`, `.beforeThisPlan`, `.other` matched by ID; `dropped == 0`.
  - `anUntaggedSnapshotOfAPlanThatAdoptedNothingIsOther`: `adoptedAt == nil` → `.other`.
  - `invalidIDsAndTimesAreDroppedAndCounted`: IDs `"ABCD…"` (64 upper-case hex), an 8-character ID, 64 hex with a trailing `'`, and a valid ID with `"time": "yesterday"` → `entries.isEmpty`, `dropped == 4`.
  - `nineFractionalDigitsAndAnOffsetParse`: `"2026-11-11T03:11:48.216226123+10:30"` → `time == Date(timeIntervalSince1970: 1_794_328_908.216)` within 0.001.
  - `anEmptyListingIsEmpty`: `"[]"` → no entries, nothing dropped.
  - `theAdoptReportIsUnchangedByTheNewFields`: `report(from:hostLabel:)` on a line with `id` and `tags` present gives the same `AdoptReport` as before (hosts, latest paths, count).
  - In `MessagesTests`: `SnapshotListReply` round-trips through `XPCCoding`, and `SnapshotEntry.isValidID` is true for 64 `a`s and false for 63, 65, upper case, and 64 `a`s where one is `a\u{301}`.
- [ ] **Step 2: Run** `swift test --filter "SnapshotListingTests|MessagesTests"`. Expected: build fails, `SnapshotEntry` and `entries(from:plan:)` not found.
- [ ] **Step 3: Implement** the types and `entries(from:plan:)`. `Entry.id` must decode for adoption's use too, so give it a default through `decodeIfPresent` rather than making old fixtures fail.
- [ ] **Step 4: Run** the same filter. Expected: pass. Then `swift test --filter "Adopt|EarlierSnapshots"`: pass.
- [ ] **Step 5: Commit** "Snapshot entries for the Restore Files list: restic's listing read with IDs and tags, each classed by who made it".

### Task 2: Restore commands for a chosen snapshot

**Files:**
- Modify: `RestoreyCore/Sources/RestoreyCore/App/RestoreCommands.swift`
- Modify: `RestoreyCore/Sources/RestoreyCore/App/DisplayFormat.swift`
- Modify: `RestoreyCore/Tests/RestoreyCoreTests/App/RestoreCommandsTests.swift`, `DisplayFormatTests.swift`

**Interfaces:**
- Consumes: `SnapshotEntry.isValidID`.
- Produces:

```swift
// DisplayFormat
/// "7 Dec 2026, 09:51", in the calendar's time zone.
public static func dateAndTime(_ date: Date, calendar: Calendar, locale: Locale) -> String

// RestoreCommands
public struct ChosenSnapshot: Sendable, Equatable {
    public var id: String
    /// As the list shows it: "7 Dec 2026, 09:51".
    public var when: String
    public init(id: String, when: String)
}
public static let folderPlaceholder = "/full/path/of/the/folder"
public static func make(plan: Plan, secrets: [SecretEntry], snapshot: ChosenSnapshot? = nil) -> [Command]
```

With a valid `snapshot`, the third command is titled `Restore the backup from <when> to Restored in your home folder` with text `restic restore <id> --target ~/Restored`, and a fourth follows, titled `Or restore one folder from it`, text `restic restore <id> --target ~/Restored --include '/full/path/of/the/folder'`. Neither needs secrets. A `snapshot` whose ID isn't valid is treated as nil. `when` goes only into the title, through `PasteSafety.shown`.

- [ ] **Step 1: Write the failing tests:**
  - `dateAndTime` with `en_AU` and Adelaide's time zone for `2026-12-06T23:21:59Z` → `"7 Dec 2026, 09:51"`.
  - `withoutASnapshotTheCommandsAreAsBefore`: `make(plan:secrets:)` equals `make(plan:secrets:snapshot: nil)`, three commands, third text `restic restore latest --host pepper --target ~/Restored`.
  - `aChosenSnapshotIsRestoredByItsID`: four commands; third and fourth texts and titles exactly as above; `revealedText == text` for both; `needsSecrets == false`; the first two commands equal the no-snapshot ones.
  - `anInvalidSnapshotIDFallsBackToLatest`: IDs `"latest; rm -rf ~"`, 64 upper-case hex → three commands, as before.
  - `theRecoveryKitsCommandsAreUnchanged`: `RecoveryKitDocument.make` for a fixture plan holds no command containing `--include` and its restore command contains `latest --host`.
- [ ] **Step 2: Run** `swift test --filter "RestoreCommandsTests|DisplayFormatTests|RecoveryKitDocumentTests"`. Expected: build fails on the missing names.
- [ ] **Step 3: Implement.** `dateAndTime` uses the file's `formatter(template:)` with `dMMMyHmm`.
- [ ] **Step 4: Run** the same filter. Expected: pass.
- [ ] **Step 5: Commit** "Restore commands take a chosen snapshot: restored by its ID, with a second command for one folder".

### Task 3: The agent's `listSnapshots` request

**Files:**
- Modify: `RestoreyCore/Sources/AgentCore/PlanRunner+EarlierSnapshots.swift` (`inRepositoryTurn` from `private` to internal)
- Create: `RestoreyCore/Sources/AgentCore/PlanRunner+SnapshotList.swift`
- Modify: `RestoreyCore/Sources/AgentCore/AgentState+Runs.swift`
- Modify: `RestoreyCore/Sources/RestoreyCore/XPC/AgentProtocol.swift`, `Agent/AgentService.swift`, `App/AgentConnection.swift`
- Create: `RestoreyCore/Tests/AgentCoreTests/SnapshotListRunnerTests.swift`

**Interfaces:**
- Consumes: `SnapshotListing.entries(from:plan:)`, `SnapshotListReply`.
- Produces:

```swift
// PlanRunner
public func listSnapshots(planID: UUID) async throws -> SnapshotListReply
// AgentState
public func listSnapshots(_ id: UUID) async throws -> SnapshotListReply   // requireRunnable first
// AgentXPC
/// → `SnapshotListReply`: the plan's host label's snapshots, newest first. Reads no secret. Refused while draining.
func listSnapshots(_ planID: String, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
// AgentConnection
func listSnapshots(_ planID: UUID) async -> Result<SnapshotListReply, AgentCallError>
```

The runner runs `.snapshots(allHosts: false)` through `inRepositoryTurn` with `recorded: false` and a `LineCollector(matching: SnapshotListing.isListing)`, reads `collector.last ?? "[]"`, and logs one line to `deps.agentLog` when `dropped > 0` (the count and the plan ID, no IDs). A step that doesn't succeed is `.operationFailed("Restorey couldn’t list this plan’s backups: \(Self.explain(...))")`; a listing that doesn't parse is `.operationFailed("Restorey couldn’t read restic’s list of snapshots")`. `AgentService` logs the count only. `AgentConnection` uses a 1200-second limit, as `previewEarlierSnapshots` does and for its reason. Add `listSnapshots` to the protocol's header comment beside the earlier-snapshots calls (refused in a config error and while draining).

- [ ] **Step 1: Write the failing tests** in `SnapshotListRunnerTests` (`@Suite(.runsRestic, .serialized)`, `RunnerFixture.make(origin: .adopted)` with `adoptedAt` set as `EarlierSnapshotsRunnerTests` does, snapshots seeded with plain restic the same way):
  - `theListHoldsThisHostsSnapshotsNewestFirstEachClassed`: seed one untagged before adoption, one tagged `restorey:<plan id>`, one tagged `restorey:<another UUID>`, one for host `otherhost` → reply has the first three IDs (not the other host's), newest first, origins `.beforeThisPlan`, `.thisPlan`, `.other` by ID, paths as seeded.
  - `anEmptyRepositoryGivesAnEmptyList`.
  - `listingRecordsNothing`: after a call, the plan's history has no new record and the plan's runs folder has no `*-snapshots.log`.
  - `listingIsRefusedWhileDraining`: with the fixture winding down, the call throws `AgentError.draining`.
- [ ] **Step 2: Run** `swift test --filter SnapshotListRunnerTests`. Expected: build fails, `listSnapshots` not found.
- [ ] **Step 3: Implement** the runner method, the state method, the protocol method, the service method (`respond(reply, "listSnapshots")`) and the connection method.
- [ ] **Step 4: Run** the filter, then `swift test --filter "EarlierSnapshotsRunnerTests|MessagesTests"`. Expected: pass.
- [ ] **Step 5: Run** `scripts/ci.sh` (the app and agent targets must build with the new protocol method). Expected: `==> All CI checks passed`.
- [ ] **Step 6: Commit** "The agent lists a plan's snapshots on request: in the repository's turn, unrecorded, refused while draining".

### Task 4: The list's logic

**Files:**
- Create: `RestoreyCore/Sources/RestoreyCore/App/RestoreSnapshotList.swift`
- Create: `RestoreyCore/Tests/RestoreyCoreTests/App/RestoreSnapshotListTests.swift`

**Interfaces:**
- Consumes: `SnapshotEntry`, `SnapshotOrigin`, `DisplayFormat.dateAndTime`, `RestoreCommands.ChosenSnapshot`.
- Produces:

```swift
/// The Restore Files window's list of backups for one plan: what is known, what is chosen, and the words for it.
public struct RestoreSnapshotList: Sendable, Equatable {
    public enum State: Sendable, Equatable {
        case fetching
        case listed([SnapshotEntry])        // never empty
        case unavailable(String)            // the sentence shown; the commands stay as `latest`
    }
    public private(set) var planID: UUID
    public private(set) var state: State
    public private(set) var selectedID: String?

    public init(planID: UUID)                               // .fetching, nothing selected
    /// The reply for `planID`. Ignored when the plan shown has changed since it was asked for.
    public mutating func arrived(_ result: Result<SnapshotListReply, String>, for planID: UUID)
    public mutating func select(_ id: String)               // ignored unless listed and present
    public struct Row: Sendable, Equatable, Identifiable {
        public var id: String; public var when: String; public var folders: String; public var madeBy: String
    }
    public func rows(home: String, calendar: Calendar, locale: Locale) -> [Row]
    public func chosen(calendar: Calendar, locale: Locale) -> RestoreCommands.ChosenSnapshot?
    /// The line under the heading while fetching; `backupRunning` adds that the list follows the backup.
    public static func fetchingText(backupRunning: Bool) -> String
    public static let emptyText: String
    public static func folders(_ paths: [String], home: String) -> String
    public static func madeBy(_ origin: SnapshotOrigin) -> String
}
```

Rules: on `.success` with entries, `state = .listed` and `selectedID` is the newest `.thisPlan` entry's, else the newest entry's. On `.success` with none, `.unavailable(emptyText)`. On `.failure(sentence)`, `.unavailable` with `"Restorey couldn’t list this plan’s backups, so these commands restore the latest one. "` followed by the sentence. `madeBy`: `this plan`, `before this plan`, `another install or plan`. `folders`: each path by its last component, the home folder itself as `Home`, a path outside the home folder in full without its leading `/`, joined with `, `. `fetchingText(false)` is `Listing this plan’s backups…`; `(true)` adds ` The list follows the backup that’s running.` `emptyText` is `This repository has no backups from this Mac yet, so there’s nothing to choose.`

- [ ] **Step 1: Write the failing tests:**
  - `theNewestOfThisPlansIsSelected`: entries newest-first `[.other, .thisPlan, .thisPlan]` → `selectedID` is the second's.
  - `withNoneOfThisPlansTheNewestIsSelected`.
  - `aReplyForAnotherPlanIsIgnored`: `arrived(.success(...), for: otherID)` leaves `.fetching`.
  - `anEmptyReplyAndAFailureAreUnavailableWithTheirSentences`: exact strings as above.
  - `twoBackupsInTheSameMinuteAreTwoRowsSelectedByID`: rows have equal `when`, different `id` and `madeBy`; `select` of the second changes `chosen()?.id` to it.
  - `selectingAnUnknownIDChangesNothing`.
  - `foldersAreNamedShortly`: `["/Users/sam"]` → `Home`; `["/Users/sam/Documents", "/Volumes/Photos"]` → `Documents, Volumes/Photos`; `["/Users/samantha"]` with home `/Users/sam` → `Users/samantha`.
  - `chosenCarriesTheRowsDate`: `chosen().when == rows()[i].when` for the selected row; nil while fetching and when unavailable.
- [ ] **Step 2: Run** `swift test --filter RestoreSnapshotListTests`. Expected: build fails, type not found.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** the filter. Expected: pass.
- [ ] **Step 5: Commit** "The Restore Files list's logic: what is listed, which backup is chosen first, and the words for each row".

### Task 5: The window, and the documents

**Files:**
- Modify: `App/RestoreFilesModel.swift`, `App/RestoreFilesView.swift`
- Modify: `README.md` ("Restore Files…" and the "restore without Restorey" section), `docs/superpowers/specs/2026-11-12-restorey-v0.1-ui-design.md` (§5, a dated note), `CHANGELOG.md`

**Interfaces:**
- Consumes: `AgentConnection.listSnapshots`, `RestoreSnapshotList`, `RestoreCommands.make(plan:secrets:snapshot:)`.
- Produces, on `RestoreFilesModel`: `private(set) var snapshots: RestoreSnapshotList`, `func loadSnapshots() async`, `func select(snapshot id: String)`; `commands` passes `snapshots.chosen(calendar: .current, locale: .current)`.

Behaviour:
- `loadSnapshots()` runs when the window opens and when `planID` changes (the `didSet` resets `snapshots` to a fresh `RestoreSnapshotList(planID:)` first). It awaits `listSnapshots(planID)`, maps `AgentCallError` to its `description`, and calls `snapshots.arrived(_, for:)` with the plan ID it asked for.
- The view, between the explanatory text and the commands: the heading `Backup to restore`; while fetching, `fetchingText(backupRunning:)` with a small `ProgressView` (`backupRunning` from the plan's status in `supervisor.lastKnownStatus`); when listed, a `List` with single selection bound to `selectedID`, three columns (`when` in monospaced digits, `folders` truncating in the middle, `madeBy` secondary), about eight rows high (`.frame(height:)`), newest first; when unavailable, the sentence as an `.explanatoryNote()`.
- Under the fourth command: `Replace /full/path/of/the/folder with the folder’s full path. It arrives inside Restored at that same path.`
- The explanatory text's last sentence stays true: the files go to Restored in the home folder.
- Each row's accessibility label is `<when>, <folders>, <madeBy>`.

- [ ] **Step 1: Implement** the model and view changes (the logic is Task 4's, already tested).
- [ ] **Step 2: Build and run the development build** (`scripts/ci.sh`'s debug build, or Xcode's RestoreyDev scheme) with a plan on a repository holding at least two snapshots. Check by hand and note each in the task report:
  1. The window opens with three commands and the fetching line, then the list; the newest of this plan's is selected and the third command's title and ID match the row.
  2. Selecting another row changes the third and fourth commands' IDs and the third's title.
  3. Copy on the third command puts exactly its text on the clipboard; no Touch ID prompt appears for listing or for copying commands 3 and 4.
  4. With the network off, reopening the window shows the unavailable sentence and the `latest` command.
  5. With VoiceOver, a row reads date, folders and who made it.
- [ ] **Step 3: Update the documents.** README: the window lists backups and the commands restore the one chosen, with the one-folder command; the recovery kit's section says it keeps `latest`. UI design §5: a note dated 7 Dec 2026 pointing at the spec. CHANGELOG `[Unreleased]`, under Added.
- [ ] **Step 4: Run** `scripts/ci.sh`. Expected: `==> All CI checks passed`.
- [ ] **Step 5: Commit** "Restore Files lists the plan's backups by date; the restore commands restore the one chosen".
