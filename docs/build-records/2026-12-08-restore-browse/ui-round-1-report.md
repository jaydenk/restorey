# UI round 1 report: after the owner's hand check (8–9 Dec 2026)

Status: DONE_WITH_CONCERNS (all view code is built but never seen running). Commits: 4327c18 `Restore Files: the
system's column browser, a percentage while reading, hidden items marked, and timings in the log`, and this report.

## Results

- Filtered tests (`RestoreBrowserTests|BackupTreeTests|RestoreFormTests|RestoreSnapshotListTests|RestoreTextTests|SettingsGeneralTests`):
  `Test run with 102 tests in 6 suites passed`.
- Debug build: `** BUILD SUCCEEDED **`, no warnings in the files touched.
- `scripts/ci.sh` (exit 0), first run, no reruns:
  - `Test run with 1709 tests in 119 suites passed after 26.523 seconds with 1 known issue.`
  - `Test run with 584 tests in 39 suites passed after 494.533 seconds.`
  - `Test run with 2 tests in 1 suite passed after 0.211 seconds.`
  - `Test run with 7 tests in 3 suites passed after 0.171 seconds.`
  - `==> All CI checks passed`

## The six items

### 1. Progress as a percentage

- `RestoreBrowser.readingProgress(_:)` returns `ReadingProgress` (text, fraction, detail); `progressText` is its text.
  With the backup's own count: "Reading this backup’s contents… 46%", rounded down, at most 99% until done, a
  determinate bar, and the count ("644,000 of about 1.4 million items") as `detail`. Past the count, or without one,
  or before anything is read: the count form (or the bare lead) with an indeterminate bar.
- `RestoreFilesView.reading`: `ProgressView(value:)` or a linear indeterminate one; the detail is the bar's and the
  line's `.help` and the bar's `accessibilityValue`.
- Tests: `theLineWhileTheContentsAreRead` (rewritten for percentages), `theProgressBarAndItsCount`. Unseen: the bar,
  tooltip and VoiceOver value.

### 2. The columns are `NSBrowser`

`App/RestoreColumnsView.swift` (new): `RestoreColumnsView` (NSViewRepresentable), `RestoreColumnsCoordinator`
(delegate, target, tooltip owner), `TickingBrowser` (NSBrowser subclass), `RestoreBrowserCell` (NSBrowserCell
subclass), `BrowserItem` (the boxed node).

- Approach: item-based delegate with a custom `NSBrowserCell` subclass. NSBrowser has no view-based rows: the SDK
  header (`NSBrowser.h`, MacOSX27.2.sdk) offers only `cellClass`/`setCellClass:`/`cellPrototype`, says item-based
  columns "do not use NSMatrix ... the implementation is private", and Apple's NSBrowser page says the class "uses the
  NSBrowserCell class to implement its user interface".
- Data: `rootItem(for:)`, `browser(_:numberOfChildrenOfItem:)`, `browser(_:child:ofItem:)`, `browser(_:isLeafItem:)`,
  `browser(_:objectValueForItem:)` (the name, so type-to-select matches names), `browser(_:willDisplayCell:atRow:column:)`
  (sets the cell's content, leaf flag and accessibility). Items are boxed per parent folder, made when that folder's
  column first asks (`RestoreBrowser.visibleChildren(of:)`), and dropped once neither the model's nor the browser's
  columns show the folder. Nothing walks the tree.
- Rows: the cell draws a system checkbox cell (`NSButtonCell`, `.switch`, `allowsMixedState`, state `.on`/`.off`/`.mixed`),
  the icon from `NSWorkspace.shared.icon(for: UTType)` (`.folder`, `UTType(filenameExtension:) ?? .data`,
  `.symbolicLink`, `.item`; cached per extension; never a file on disk), the name (middle-truncated), a file's size and
  date in secondary text, and `NSBrowserCell.branchImage` for a folder. What it draws is the cell's
  `representedObject`, since Swift stored properties on an NSCell subclass aren't safely copied when cells are copied.
- Tick box click: `TickingBrowser.hitTest(_:)` returns the browser itself when the point is on a tickable row's box
  area (`getRow(_:column:for:)` + `frame(ofRow:inColumn:)`), and `mouseDown` ticks; every other click goes to the
  browser's private columns, so selection and opening are NSBrowser's.
- Keys: arrows, left/right between columns and type-to-select are NSBrowser's (`sendsActionOnArrowKeys = true`, so
  the model follows the keys). A local key monitor, only while the window's first responder is inside the browser and
  no modifier is held: Space toggles the selected item and is swallowed; Return/Enter is replaced by a right-arrow
  event (a local monitor may return a different event).
- A name that can't be ticked: no box; the tooltip says why.
- Tooltips: one tooltip area over the browser (`addToolTip`, re-added on resize), owner looks up the row under the
  point (`Row.help`); expansion tooltips are switched off for rows that have their own
  (`browser(_:shouldShowCellExpansionForRow:column:)`).
- VoiceOver: in `willDisplayCell`, `setAccessibilityLabel(row.accessibilityLabel)` (name, kind, size, "hidden", tick
  state), `setAccessibilityHelp(row.help)`, and a "Tick"/"Untick" `NSAccessibilityCustomAction`.
- One source of truth: the coordinator calls `model.open`/`model.toggle` and then `sync()`, which sets
  `selectionIndexPath` to the model's place when they differ (search result revealed, carried place, hidden toggle),
  scrolls to it, and redraws ticks with `reloadData(forRowIndexes:inColumn:)` for the rows `RestoreBrowser.redraws(after:)`
  names: the row on the way down in each column above the highest entry whose box changed, every row (only on-screen
  ones are redrawn, per the header) in columns inside it. If more than one tick change happened since the last draw,
  every column's on-screen rows. Never `loadColumnZero` for ticks.
- Search results stay a SwiftUI list; revealing a result sets the model's place, and the browser, made afresh when
  the results give way to it, selects that path.
- Tests (pure): `aTickRedrawsTheRowsOnTheWayDownAndInsideWhatChanged`, `aTickElsewhereRedrawsOnlyTheColumnsItTouches`,
  `aBoxThatCantChangeRedrawsNothing`. Everything in `RestoreColumnsView.swift` is unseen.

### 3. Hidden items

- `BackupTree.isHidden` (own name begins with "."), `isConcealed` (hidden or inside a hidden folder, worked out once
  as the tree is built). `RestoreBrowser.showsHidden` (default on), `Row.isHidden`, `Row.help` ("Hidden item" and the
  can't-tick reason), "hidden" in the VoiceOver label, `hiddenNote`, `visibleChildren(of:)`. Off: hidden rows leave the
  columns, and search (`scan(... includingHidden: false)`) leaves out hidden items and everything inside hidden
  folders; a folder or file open inside a hidden folder closes back to the folder above the hidden one. Ticks and
  totals unchanged.
- "Show hidden items" checkbox beside the search field (`RestoreFilesModel.showsHidden`, kept across plan changes for
  the window's lifetime; changing it searches again). The note shows under the browser. Rows dimmed (cell at 50%;
  search rows at 50% opacity).
- Tests: `aNameBeginningWithADotIsHiddenAndSoIsEverythingInsideIt`, `searchCanLeaveOutHiddenItemsAndWhatIsInsideThem`,
  `aHiddenItemIsShownMarkedByDefault`, `hiddenItemsCanBeLeftOutOfTheColumnsWithANote`,
  `aFolderOpenInsideAHiddenOneClosesWhenHiddenItemsGo`, `tickingAFolderStillCoversItsHiddenItemsAndTheTotalsCountThem`,
  `searchLeavesOutHiddenItemsWhenTheyArentShown`. Unseen: the dimming, the checkbox, the tooltip.

### 4. Search

- (a) `RestoreBrowser.searchLogLine` writes "Restore Files: a search scanned N entries in X s and found M" (or
  "stopped early, replaced by a newer one, after scanning N entries"), never the text, to `supervisor.log` (`app.log`).
- (b) `BackupTree.scan(for:limit:includingHidden:isCancelled:)` asks `isCancelled` every `cancellationStride` (4,096)
  entries and returns `Scan` (nodes, scanned, cancelled); `search(_:limit:)` is a wrapper. The model runs it in a
  detached task cancelled through `withTaskCancellationHandler` when the window's search task is cancelled, with
  `isCancelled: { Task.isCancelled }`.
- (c) A small spinner by the field while a search runs (`RestoreFilesModel.searching`).
- The 250 ms debounce is unchanged: nothing found argues for changing it; the obsolete-search pile-up it partly
  guarded against is now stopped at the source.
- Tests: `aCancelledScanStopsEarly`, `aScanSaysHowManyEntriesItLookedAtAndStopsAtItsLimit`,
  `theLogSaysHowLongASearchTookButNotWhatWasSearchedFor`. Unseen: the spinner; the cancellation wiring in the model.

### 5. Reopening

- `RestoreBrowser.KeptContents`: one tree, keyed by plan and snapshot. `SnapshotListCache` (WindowRouter's, app
  lifetime) holds it; `loadContents` uses it before asking the agent (only a stop of the window's own earlier read, if
  one is outstanding, is sent), else keeps the newly built tree, replacing the one before. A
  `DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)` source, activated as the
  Dispatch documentation says (sources start inactive), drops it.
- Timings: the agent's reply, decompress+parse (`SnapshotIndex.parse`) and tree build (`BackupTree(_:)`) are measured
  separately and logged (`contentsLogLine`); a kept-tree open logs `keptContentsLogLine`.
- README's sentence on what the encryption doesn't protect now names the kept tree.
- Tests: `oneBackupsContentsAreKeptForReopening`, `theLogSaysHowLongEachStageOfOpeningABackupTook`. Unseen: the
  wiring, and that memory-pressure events arrive.

### 6. The pointer to the setting

- `RestoreBrowser.settingPointer(keepNewBackupsReady:)`: only while reading and the agent's status says the setting is
  false. Under the progress line with "Open Settings…", which calls `WindowRouter.showSettings(pane: .general)`
  (passed into the model as `openGeneralSettings`).
- Test: `whileReadingItPointsAtTheSettingWhenItIsOff`. Unseen: the line and button.

## Documentation relied on

- `NSBrowser.h` and `NSBrowserCell.h`, `NSCell.h`, `NSWorkspace.h` in MacOSX27.2.sdk (signatures, the item-based
  delegate, `reloadDataForRowIndexes:inColumn:` "For rows that are visible ... will be redrawn",
  `frameOfRow:inColumn:` in browser coordinates, `getRow:column:forPoint:`, `selectionIndexPath`, rowHeight, column
  resizing, `iconForContentType:`).
- developer.apple.com: NSBrowser (overview: "uses the NSBrowserCell class to implement its user interface"),
  NSBrowserDelegate (Swift names of the item-based and display methods), `DispatchSource.makeMemoryPressureSource`
  (sources start inactive; call `activate()`).
- NSEvent `addLocalMonitorForEvents` (a handler may return the event, a new event, or nil); NSView `hitTest(_:)`
  (point in the superview's coordinates); `NSViewToolTipOwner`.

## Decisions the brief didn't settle

- Read with a total but 0 read yet: the bare lead with an indeterminate bar (nothing to go on yet), as before.
- Percentage rounds down, so 99.9% reads 99% and 100% never shows before the columns do.
- Hidden is decided by the entry's own name for the marking, but by the whole path for what is left out when hidden
  items aren't shown: something inside a hidden folder can't be revealed without that folder open.
- A place inside a hidden folder (carried, or open when the box is unticked) opens the folder above the hidden one.
- Space ticks even right after typed letters, as Finder's Space is Quick Look whatever was typed: a name with a space
  can't be typed-to-select past the space.
- Return is turned into a right-arrow event, so it does exactly what NSBrowser's right arrow does.
- The browser is made afresh when search results give way to it, re-selecting the model's place, rather than kept
  hidden behind the results.
- Unticking "Show hidden items" reloads the columns from column 0 (their entries change) and re-selects the place;
  only ticks are bound to redraw rows alone.
- Columns: user-resizable (Finder's), 230 pt default, 160 pt minimum, 20 pt rows, `controlBackgroundColor`.
- Button text "Open Settings…".
- The pointer is hidden when the agent's status doesn't carry the setting (an older agent).
- Log lines use plain numbers and seconds to the millisecond in POSIX format, not the user's locale.
- The kept tree is not dropped by Settings ▸ General's Clear… (it removes listings on disk); see concerns.

## Concerns

- Nothing in `RestoreColumnsView.swift` has been seen running. In particular, unconfirmed from documentation:
  - that the item-based browser's private columns call our cell subclass's `drawInterior(withFrame:in:)` (and not
    draw the image/title themselves) and set `backgroundStyle` to `.emphasized` on the selected row;
  - that `hitTest(_:)` on the browser is reached before the private column views for a click on the box (AppKit asks
    superviews first, so it should be), and that claiming the click doesn't upset the browser's first responder;
  - that setting `selectionIndexPath` programmatically doesn't send the action (if it does, the model is told the
    same place again, harmless);
  - whether VoiceOver reads the accessibility label, help and custom action set on the prepared cells, or the
    private columns' own description (the cell's string, the name);
  - whether one tooltip area on the browser shows over its private subviews;
  - whether the private column views pass Space up before the key monitor sees it (the monitor runs first, so it
    should not matter);
  - the 16 pt checkbox and icon in a 20 pt row, and the right edge layout with the branch arrow.
- Clear… in Settings removes the listings but leaves the kept tree in the app's memory until another backup is opened,
  memory pressure, or quit. A ticket in TODO.md asks whether Clear should drop it too.
- The memory-pressure source never fires in tests; the drop is two lines.
