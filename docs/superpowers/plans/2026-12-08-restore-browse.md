# Browse a Backup's Files Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Restore Files shows the chosen backup's folders in columns, with tick boxes and search, and restores everything ticked in one go.

**Architecture:** The background agent reads a backup's whole listing once (`restic ls --json --no-lock`, outside the repository's queue) and streams it into a compact lzfse-compressed index file in the user's Caches. The app opens that file directly, off its main thread, into an in-memory tree that does the browsing, ticking and search with no further calls. Stage 1's restore is widened from one path to several, all on restic's command line, and each ticked item is checked afterwards. A setting makes the agent read each new backup's listing when the backup ends.

**Tech Stack:** Swift 6.4, Swift Testing, SwiftUI/AppKit, Compression (lzfse), XPC, restic 0.20.0 (`vendor/restic`).

**Spec:** `docs/superpowers/specs/2026-12-08-restore-browse-design.md`. Builds on stage 1 (`docs/superpowers/specs/2026-12-08-restore-in-app-design.md`, branch `restore-in-app`, PR #13).

## Global Constraints

- Australian English in every sentence shown. Times stored in UTC, shown in local time.
- No secret enters the app. The index is private: file mode 0600 in a 0700 folder, never logged, never in a diagnostic report, never sent over XPC.
- Index path: `<Identity.cachesDirectory()>/listings/<plan UUID>/<snapshot ID>.listing`. Written to `<name>.partial` and renamed only when restic exited 0 and the header's count equals the records written.
- `restic ls --json --no-lock -- <id>` for the whole backup; never one folder at a time; never `restic diff`.
- A restore's items are always on the command line (`--include=<escaped pattern>`), never in a pattern file. A selection is refused past `RestoreSelection.itemLimit`.
- After a multi-item restore every requested item is checked for at its place in the new folder.
- Nothing reads the disk on the agent's actors (`StatusPathPurityTests`): index and folder work goes through `RestoreFolder.offActor` or `OwnThread`.
- The app never opens an index on the main actor.
- Stored shapes stay readable: a stage 1 `restore` record (one `path`) still decodes; new optional fields decode as absent.
- Tests: from `RestoreyCore/`, `swift test --filter "<Suites>" 2>&1 | /usr/bin/grep -a -E "error:|recorded an issue|Test run"`. Real-restic suites use `@Suite(.runsRestic, .serialized)` and `RunnerFixture`. Runs over two minutes go in the background.
- Commits carry no Co-Authored-By, session link or generated-by footer. `TODO.md` is never added.
- *Note (8 Dec 2026):* the design's section "The index file is encrypted" (Task 6b) supersedes "never sent over XPC"
  above and the Architecture's "the app opens that file directly": only the agent opens a listing, and it sends the
  decrypted, still compressed contents to the app in one `loadIndex` reply.

## Review Focus

1. A name holding a tab, a newline, `$`, a trailing space or 255 bytes of non-ASCII round-trips through the index and, where tickable, restores exactly. (Tasks 1, 3.)
2. A ticked item the backup doesn't hold (the index was of another backup, or stale): reported missing, folder marked incomplete, never "Restored". (Task 3.)
3. An index file truncated, corrupt, of another version, or left as `.partial` by a killed agent: never shown as a backup's contents. (Tasks 1, 4.)
4. Two reads asked for at once (the window's and the setting's), a Clear during a read, the window closed mid-read, the plan deleted mid-read: one restic at most, no file left half-written, nothing hangs. (Task 4.)
5. A 1.4-million-entry index: opens, lists a folder, ticks the root and searches within the limits in Task 2, measured in Swift. (Task 2.)

---

### Task 1: The index file

**Files:**
- Create: `RestoreyCore/Sources/RestoreyCore/Restic/SnapshotIndex.swift`, `RestoreyCore/Sources/RestoreyCore/Restic/LsNode.swift`
- Create: `RestoreyCore/Tests/RestoreyCoreTests/Fixtures/ls.ndjson` (captured from `vendor/restic` on a scratch repository holding a folder, a file, a symlink, an empty folder and names with a tab, a newline and non-ASCII)
- Test: `RestoreyCore/Tests/RestoreyCoreTests/Restic/SnapshotIndexTests.swift`, `LsNodeTests.swift`

**Interfaces (produced):**
- `public struct IndexEntry: Sendable, Equatable { depth: UInt16; kind: Kind; size: Int64; modified: Date; name: String }`, `enum Kind: UInt8 { folder, file, link, other }`. `depth` 1 is a top-level entry.
- `public enum LsNode { static func entry(fromLine: ArraySlice<UInt8>) -> IndexEntry? }`: one `ls --json` line; nil for the snapshot line and anything that isn't a node. `depth` is the number of `/` in the node's `path`.
- `public final class SnapshotIndexWriter`: `init(snapshotID: String, partial: URL) throws`, `func append(_ entry: IndexEntry) throws`, `func finish(renamingTo final: URL) throws -> Int` (count), `func abandon()` (removes the partial). Streams through `compression_stream` (lzfse); never holds the listing in memory.
- `public enum SnapshotIndex`: `static let formatVersion: UInt32 = 1`; `static func read(_ url: URL, expecting snapshotID: String) throws -> [IndexEntry]`, throwing `SnapshotIndexError { unreadable, wrongVersion, wrongSnapshot, truncated }`; `static func url(caches: URL, planID: UUID, snapshotID: String) -> URL`.
- File layout (left to the builder within these): magic, version, snapshot ID, entry count, then records; integers little-endian; names as UTF-8 with a length prefix; the count written by `finish`.

- [ ] **Step 1: Capture the fixture** in the scratchpad with `RESTIC_PASSWORD=test`.
- [ ] **Step 2: Write failing tests:** every fixture line maps to the expected entry or nil; write then read returns equal entries for names with a tab, a newline, `é`, 255 bytes, and an empty folder; a file cut at each of three points throws `.truncated` or `.unreadable`; a wrong version throws `.wrongVersion`; another snapshot's ID throws `.wrongSnapshot`; `abandon` leaves no file; `finish` leaves no `.partial`; the file's mode is 0600.
- [ ] **Step 3: Run** `swift test --filter "SnapshotIndexTests|LsNodeTests"` — Expected: compile errors.
- [ ] **Step 4: Implement.**
- [ ] **Step 5: Run** — Expected: passed.
- [ ] **Step 6: Commit** `Browse: the backup index file and restic's ls lines`.

### Task 2: The tree: browsing, ticks and search

**Files:**
- Create: `RestoreyCore/Sources/RestoreyCore/App/BackupTree.swift`
- Test: `RestoreyCore/Tests/RestoreyCoreTests/App/BackupTreeTests.swift`

**Interfaces:**
- Consumes: `[IndexEntry]` in restic's depth-first order.
- Produces `public struct BackupTree: Sendable`:
  - `init(entries: [IndexEntry])`; `typealias Node = Int32` (index into the entries); `static let root: Node = -1`.
  - `func children(of: Node) -> [Node]`, `func entry(_: Node) -> IndexEntry`, `func path(of: Node) -> String` (absolute), `func node(atPath: String) -> Node?`, `func parent(of: Node) -> Node`.
  - `func canTick(_: Node) -> Bool` (false when the name holds a control character).
  - `public struct Ticks: Sendable, Equatable` with `mutating func set(_ node: Node, ticked: Bool, in tree: BackupTree)`, `func state(of: Node, in: BackupTree) -> TickState { ticked, clear, mixed }`, `func selectedPaths(in: BackupTree) -> [String]` (reduced: a wholly ticked folder alone, never its contents; an untickable child of a ticked folder is covered by the folder), `func totals(in:) -> (items: Int, bytes: Int64)`, `func carried(from: BackupTree, to: BackupTree) -> (ticks: Ticks, dropped: Int)`.
  - `func search(_ text: String, limit: Int) -> [Node]`: names containing the text, case- and diacritic-insensitive, in tree order.
- Ticks are stored sparsely (the reduced set), not one flag per entry.

- [ ] **Step 1: Write failing tests:** children and paths on a small tree; `node(atPath:)`; ticking a folder ticks all inside; unticking one child makes the parent and its ancestors mixed and `selectedPaths` its siblings; re-ticking it reduces back to the folder; ticking every child reads as the folder ticked; an untickable name can't be ticked alone and is covered by its folder; `totals`; `carried` keeps paths the other tree has and counts those it hasn't; search folds `É`/`e` and case, keeps tree order, respects `limit`, and finds the same name in two folders.
- [ ] **Step 2: Write the size test** (`.timeLimit(.minutes(2))`): 1,400,000 synthetic entries (260,000 folders, depth to 12) written with `SnapshotIndexWriter` and read back. Asserted limits, measured with `ContinuousClock`: read + `BackupTree.init` under 4 s; `children(of:)` of a 10,000-entry folder under 50 ms; ticking the root and `state(of:)` on 100 nodes under 50 ms; a search with no match under 1.5 s. Print the measured figures.
- [ ] **Step 3: Run** `swift test --filter "BackupTreeTests"` — Expected: compile errors.
- [ ] **Step 4: Implement.** Children by a first-child/next-sibling or offset array built in one pass; no per-node objects.
- [ ] **Step 5: Run** — Expected: passed. If a limit is missed, change the representation, not the limit; ledger the figures.
- [ ] **Step 6: Commit** `Browse: the in-memory tree, ticks and search`.

### Task 3: Restoring several items

**Files:**
- Modify: `RestoreyCore/Sources/RestoreyCore/Restic/RestoreSelection.swift`, `ResticInvocation.swift`, `RestoreEnding.swift`, `RestoreDestination.swift`, `RestoreyCore/Sources/RestoreyCore/App/RestoreText.swift`, `HistoryPresentation.swift`, `RestoreyCore/Sources/AgentCore/PlanRunner+Restore.swift`, `RestoreFolder.swift`
- Test: additions to `RestoreSelectionTests`, `ResticInvocationTests`, `ResticInvocationAcceptanceTests`, `RestoreEndingTests`, `RestoreDestinationTests`, `RestoreRunnerTests`

**Interfaces:**
- `RestoreSelection` gains `public let paths: [String]` (empty: everything) and `init?(snapshotID:paths:)`; `path` stays as the single item's (`paths.count == 1`). Validation per path as today; duplicates and a path inside another are refused; more than `itemLimit` paths, or patterns totalling more than `patternByteLimit` (builder's figures, near 1,000 and 200 kB), is refused. `sharedFolder: String?` (deepest folder holding every item; the item's parent for one), `includePatterns: [String]` (relative to it, escaped as stage 1).
- Coding: `{"snapshotID":…,"paths":[…]}`; a stored `{"snapshotID":…,"path":…}` decodes as one path; one path encodes in the old shape.
- `public struct RestoreItems: Codable, Sendable, Equatable { snapshotID: String; sharedFolder: String?; count: Int; names: [String] }`: what History and the status keep of a selection. `count` 0 is everything; `names` is the first `RestoreItems.namesKept = 5` item names. `RestoreSelection.items: RestoreItems`. A stored stage 1 shape (`{"snapshotID":…,"path":…}` beside `type`) decodes as one item: `sharedFolder` its parent, `names` its name.
- `ResticOperation.restore(RestoreItems)` (was `RestoreSelection`), and `RestoreState.selection` and `RestoreReport.selection` become `items: RestoreItems`. The full list travels only in `RestoreRequest.selection` and reaches the builder as `ResticContext.restoreSelection: RestoreSelection?`, beside `restoreTarget`; `makeInvocation(.restore)` reads the paths from there and builds nothing without it.
- Invocation: `restore … --target=<dir> --include=<p1> --include=<p2> … -- <id>:<shared folder>`.
- `RestoreFolder.missing(_ items: [String], sharedFolder: String, in target: URL) -> [String]` (lstat each, off-actor).
- `RestoreEnding.read` gains `missing: [String]`: any missing item makes the ending `.withFailures`, each listed as "Not in this backup".
- `RestoreDestination.name`: one item as today; several `Restored 3 items <date>`.
- Texts: History `Restored 3 items`; window `Restored 4,646 items to Downloads` unchanged.

- [ ] **Step 1: Write failing tests** for each rule above, including: shared folder of `/a/b/x` and `/a/c/y` is `/a` with patterns `/b/x`, `/c/y`; `/a/x` and `/a/x/y` refused; the old JSON decodes; 1,001 paths refused. Acceptance (real restic): two files in one folder; two files named `notes.txt` in different folders arrive at `b/notes.txt` and `c/notes.txt`; names `$HOME.txt` and `trail ` (trailing space) and `we[i]rd *?` restore exactly; an include that matches nothing leaves that item out and exits 0. Runner: that last case ends `.withFailures` naming the item, folder ` (incomplete)`; a three-item restore's record and `lastRestore` carry the summary, not three paths.
- [ ] **Step 2: Run** the selection, invocation and ending suites — Expected: compile errors.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** those suites plus `ResticInvocationAcceptanceTests`, then `RestoreRunnerTests` in the background — Expected: passed.
- [ ] **Step 5: Commit** `Restore: several items in one restore, each checked afterwards`.

### Task 4: The agent reads and keeps indexes

**Files:**
- Create: `RestoreyCore/Sources/AgentCore/PlanRunner+Index.swift`, `RestoreyCore/Sources/AgentCore/IndexStore.swift`
- Modify: `PlanRunner.swift`, `PlanRunner+Listings.swift` (`clearResticCache`), `CacheSizeMeter.swift`, `PlanRunner+SnapshotList.swift` (housekeeping after a list), `SnapshotListing.swift` + `Messages.swift` (`SnapshotEntry.itemCount: Int?` from the snapshot's `summary`: `total_files_processed + dirs_new + dirs_changed + dirs_unmodified`), `AgentState*.swift`, `ResticProcess.swift` (a raw-line hook: `run(onLine:)` giving undecoded lines, so 1.4 million lines aren't parsed as messages), `AgentProtocol.swift`, `Agent/AgentService.swift`, `App/AgentConnection.swift`, `RunnerDependencies.swift` (`listingsDirectory: URL`), `Agent/main.swift`, `StatusPathPurityTests.swift` (allowlist `IndexStore` with its reason)
- Test: `RestoreyCore/Tests/AgentCoreTests/IndexRunnerTests.swift`, `IndexStoreTests.swift`, additions to `SnapshotListingTests`, `CacheClearRunnerTests`, `CacheSizeMeterTests`

**Interfaces:**
- `enum IndexStore` (disk work, always off-actor): `existing(planID:snapshotID:) -> URL?` (touches the file's modification date), `remove(planID:)`, `prune(planID:keeping: Set<String>, limitBytes: Int64) -> Int` (removes files for snapshots not kept, `.partial` files, then least recently used past the limit), `totalBytes() -> Int64`, `clear()`.
- `public struct IndexRequest: Codable { planID: UUID; snapshotID: String; itemCount: Int? }`; `public struct IndexProgress: Codable, Equatable { planID: UUID; snapshotID: String; read: Int; expected: Int? }`; `AgentStatus.indexing: IndexProgress?` (optional).
- `PlanRunner.indexSnapshot(_ request: IndexRequest, for requester: IndexRequester) async throws` where `enum IndexRequester { window, setting }`: returns when the index file exists (at once when it already does). One read at a time across the agent. A `.window` request for another snapshot cancels a `.setting` read (re-queued after) or a `.window` one (dropped). `cancelIndexing(requester: .window)` stops only a window's read.
- `AgentXPC.indexSnapshot(_ request: Data, withReply:)` → `AgentStatus` (the app then opens the file at `SnapshotIndex.url`), `cancelIndexing(withReply:)`. `AgentConnection.indexSnapshot` has no timeout.
- Registered as a measurement while restic runs (a drain waits; a plan's delete stops it and removes its listings). Utility priority. Not recorded. Refused while draining.
- `clearResticCache` cancels a read, then clears restic's cache and the listings; the meter's bytes include `IndexStore.totalBytes()`.

- [ ] **Step 1: Write failing tests** (`IndexRunnerTests`, real restic): after `indexSnapshot`, `SnapshotIndex.read` equals what `restic ls --json` lists for that backup (compared entry by entry via `LsNode`); a second request starts no restic (supervisor never sees a pid; the file's date moves); it completes while the repository's queue is held; progress reaches the status and clears; refused while draining; a delete of the plan mid-read (helper gate) completes and leaves no file or `.partial`; a window request for snapshot B during a setting read of A reads B first, then A; `cancelIndexing(.window)` leaves a setting read running; a failed read (wrong password) throws the sentence and leaves no file; a corrupt existing file is replaced. `IndexStoreTests`: prune removes unlisted and `.partial` files and trims least-recently-used first. Clear during a read stops it and leaves the folder empty.
- [ ] **Step 2: Run** `swift test --filter "IndexRunnerTests|IndexStoreTests"` — Expected: compile errors.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** those suites, `StatusPathPurityTests`, `SnapshotListRunnerTests`, `CacheClearRunnerTests` — Expected: passed.
- [ ] **Step 5: Commit** `Browse: the agent reads a backup's listing into an index and keeps it`.

### Task 5: "Keep new backups ready to browse"

**Files:**
- Create: `RestoreyCore/Sources/RestoreyCore/Config/RestoreSettings.swift`
- Modify: the config type that holds `network` and `notifications` (optional `restore`, default off), `AgentState+Plans.swift` (`saveRestoreSettings`), `AgentStatus` (`restore: RestoreSettings?`), `AgentProtocol.swift`, `Agent/AgentService.swift`, `App/AgentConnection.swift`, `PlanRunner+Interrupts.swift` (`end`: after a backup run that made a snapshot, when the setting is on, queue `indexSnapshot(…, for: .setting)` in a task of its own), `App/Settings/GeneralPane.swift`, `RestoreyCore/Sources/RestoreyCore/App/SettingsGeneral.swift`
- Test: additions to `AgentStateTests`, `IndexRunnerTests`, `SettingsGeneralTests`, the config coding tests

**Interfaces:**
- `public struct RestoreSettings: Codable, Sendable, Equatable { keepNewBackupsReady: Bool = false }`.
- Toggle text: "Keep new backups ready to browse"; note: "Reads each backup's contents when it finishes, about a minute for a home folder, so Restore Files opens it at once. Off, a backup's contents are read the first time you browse it."

- [ ] **Step 1: Write failing tests:** a config without the key decodes with it off; saving round-trips and pushes a status carrying it; with it on, a backup is followed by its index (and by none when off, or when the backup made no snapshot); the next backup asked for during that read starts without waiting for it; turning it on reads nothing older.
- [ ] **Step 2: Run** — Expected: compile errors.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** the suites; build the app (`xcodebuild -project Restorey.xcodeproj -scheme Restorey -configuration Debug -derivedDataPath build/dd-check build | /usr/bin/grep -a -E "^\*\* BUILD|: error:"`) — Expected: passed, `** BUILD SUCCEEDED **`.
- [ ] **Step 5: Commit** `Browse: the setting that keeps new backups ready to browse`.

### Task 6: The window

**Files:**
- Create: `RestoreyCore/Sources/RestoreyCore/App/RestoreBrowser.swift` (pure state), `App/RestoreBrowserView.swift`
- Modify: `App/RestoreFilesModel.swift`, `App/RestoreFilesView.swift`, `RestoreyCore/Sources/RestoreyCore/App/RestoreForm.swift`
- Test: `RestoreyCore/Tests/RestoreyCoreTests/App/RestoreBrowserTests.swift`, additions to `RestoreFormTests`

**Interfaces:**
- `public struct RestoreBrowser: Sendable` — `enum Contents { reading(IndexProgress?), ready(BackupTree), unavailable(String) }`; `columns: [Node]` (the open folders, root first); `ticks: BackupTree.Ticks`; `searchText`; `mutating func open(_ node)`, `toggle(_ node)`, `arrived(_ tree: BackupTree, for snapshotID: String)` (opens at `home` when the tree holds it; carries held ticks and the open path, recording `dropped`), `failed(_ sentence:)`, `backupChanged(to:)` (holds ticks and path); `rows(in column:) -> [Row]` (`name`, `kind`, `size`/`modified` text, `tick: TickState`, `canTick`, `isOpen`); `searchRows(limit: 500)`; `summary` ("3 items ticked, 1.2 GB"); `selection(snapshotID:) -> Result<RestoreSelection, RestoreForm.Problem>` adding `.tooManyItems` ("That's too many separate items for one restore. Tick the folder they're in instead, and remove what you don't want afterwards.").
- `progressText`: "Reading this backup's contents… 640,000 of about 1.4 million items" / "… 640,000 items".
- Model: on a backup chosen, `indexSnapshot` then `SnapshotIndex.read` + `BackupTree.init` in a detached task, result applied on the main actor if that backup is still chosen; `close()` and a change of backup call `cancelIndexing`. Restore uses the browser's selection when contents are ready, the path field otherwise.
- View: columns in a horizontal scroll, each a `List`; a row is a checkbox (mixed state via `NSButton` or an SF Symbol button), an icon by kind, the name, size and date for files, a chevron for folders. Keyboard: arrows move, space ticks. Each row's accessibility label: name, kind, size, and "ticked", "not ticked" or "partly ticked".

- [ ] **Step 1: Write failing tests** for `RestoreBrowser`: opens at home; opening a folder truncates deeper columns; toggling updates states and the summary; a new backup keeps the path and ticks that exist and reports the dropped; an answer for a backup no longer chosen is ignored; `selection` for nothing ticked, one item, several, too many; each progress and failure sentence.
- [ ] **Step 2: Run** `swift test --filter "RestoreBrowserTests|RestoreFormTests"` — Expected: compile errors.
- [ ] **Step 3: Implement** the state, then the model and views.
- [ ] **Step 4: Run** the filter; build the app — Expected: passed, `** BUILD SUCCEEDED **`.
- [ ] **Step 5: Commit** `Restore Files browses the chosen backup: columns, ticks and search`.

### Task 6b: Encrypt the index (added 8 Dec 2026, on the owner's instruction)

See the design's "The index file is encrypted". `SecretKey.listingKey(UUID)`; `SnapshotIndexWriter` and the reader
take a `SymmetricKey` and seal the compressed stream in AES-256-GCM chunks with the header, plan, snapshot, chunk
number and last-chunk flag authenticated; the agent makes and keeps the key, opens listings, and serves the decrypted
compressed contents to the app through a new request; the app stops reading the file. Tests: wrong key, altered,
truncated at a chunk boundary, reordered chunks, another backup's or plan's file, the key deleted with the plan, a
listing written before encryption discarded, and the key absent from the recovery kit, logs and the helper.

### Task 7: Documents and the full check

**Files:** `README.md` (Restore Files; the setting; what the listings are and where they live), `docs/superpowers/specs/2026-11-12-restorey-v0.1-ui-design.md` §5 and §6.1, `CHANGELOG.md`, `docs/release-checklist.md` step 4 (tick a folder in the browser)

- [ ] **Step 1: Write the documents.**
- [ ] **Step 2: Run** `scripts/ci.sh` in the background — Expected: `==> All CI checks passed`.
- [ ] **Step 3: Commit** `README, UI design note, changelog and release checklist: browsing a backup`.
