# UI round 2 report: after the owner's hand check of build 860 (9 Dec 2026)

Two jobs in the Restore Files window. Commits: 059200b `Restore Files: a click on a tick box ticks it; the box is
looked for where the cell draws it, not 16 pt to its left at the row's edge` (job 1), and the commit holding this report
(job 2). No real backup, listing or RestoreyDev was used: everything below ran on a scratch harness with a made-up tree
(`/Users/k/{Documents/{a.txt, b.txt, bad\nname}, notes.txt, Music}, /Volumes`).

## Job 1: a click on a tick box did nothing

### Reproduction

A scratch Swift package (outside the repository) compiled the real `App/RestoreColumnsView.swift`,
`App/RestoreBrowserView.swift`, `App/Controls/TextStyles.swift` and `App/Controls/OptionKeyMonitor.swift` against the
real `RestoreyCore`, with a stand-in `RestoreFilesModel` holding only what the coordinator and the browser view read
(`browser`, `rowFormat`, `open`, `toggle`, search and hidden-items bindings). It hosted the real `RestoreBrowserView`
under a backups `List`, padded and 760 pt wide, in an `NSHostingController` with the window router's sizing options.

What didn't reproduce it, and why each was ruled out:

- Synthesised mouse-downs sent through `NSWindow.sendEvent` to a point computed from `frame(ofRow:inColumn:)` and
  `tickBoxArea(inRow:)` ticked, in every hosting arrangement tried (a plain `NSView`, an `NSHostingView`, an
  `NSHostingController`, with and without the stroked overlay, the real `RestoreBrowserView`). The closures were set,
  `canTick` was true, `getRow` and `frame(ofRow:)` agreed (both are in the browser's coordinates, as `NSBrowser.h`
  says), and SwiftUI's hit testing (`PlatformHitTestingManager` → `AppKitPlatformViewHost`) did ask the browser's
  `hitTest`, which returned the browser. The harness computed its click point with the same geometry as the code under
  test, so it could only ever agree with it.
- The harness process could not be made active (macOS refuses activation without user input), so a click on its
  window was a first click and AppKit swallowed it; the window path was checked by letting the first click through in
  a scratch copy only.

What reproduced it: a real click on the box as drawn. The harness window was put on screen and clicked with real
WindowServer mouse events at the pixel where the screenshot showed the box (`a.txt`'s box). Instrumented copy, old code:

```
window.sendEvent leftMouseDown at (537.5, 319.5)
  [hitTest] point=(517.5, 263.5) ... box=nil -> NSBrowserTableView
TICK toggles=[] key=false active=false sel=Optional([0, 0, 0, 0])
```

No tick; the row was chosen instead (selection path `[0,0,0,0]`), exactly the owner's report.

### Cause, with evidence

On macOS 27 each `NSBrowser` column is an `NSBrowserTableView` (`NSBrowserTableView` → `NSTableView` → `NSControl`),
inset style (`style` 2), and it draws the row's cell in `frameOfCell(atColumn:row:)`, which is 16 pt in from the row's
leading edge and narrower (the system's arrow is drawn outside it). Logged from `drawInterior` for the same rows:

```
[draw] a.txt cellFrame(browser)=(506.0, 254.0, 191.5, 20.0) frameOfCell=(506.0, 254.0, 191.5, 20.0) rect(ofRow)=(490.0, 254.0, 229.0, 20.0) style=2
ROWFRAME c3 r0 (490.0, 254.0, 229.0, 20.0)
```

`frame(ofRow:inColumn:)` is the whole row (490 here; its header says "including the area for the expandable arrow").
`TickingBrowser.tickBox(at:)` measured the click area from it: x 490–513. The cell draws the box from its own frame:
x 510–526. A click on the box's middle (518) was outside the area, so `hitTest` fell through to the column's table and
the click chose the row. Only the box's leftmost 3 pt could tick, which is why nothing seemed to. Space worked because
it goes through the key monitor, not the geometry.

### Fix

- `TickBoxLayout` (`RestoreyCore/Sources/RestoreyCore/App/TickBoxLayout.swift`): the box and the click area, both from
  the frame the cell is drawn in. Pure, no CoreGraphics helpers, since the agent links the package.
- `RestoreBrowserCell.drawInterior` draws the box at `TickBoxLayout.box(inCellFrame:)`.
- `TickingBrowser.tickBox(at:)` asks for the cell's frame: AppKit's own hit test under the point (`super.hitTest`)
  finds the column's table, the view the click would otherwise go to; its `frameOfCell(atColumn:row:)`, converted to
  the browser's coordinates, is the frame `drawInterior` gets (the log above shows them equal). The click ticks when it
  is in `TickBoxLayout.clickArea(inCellFrame:)` and the row can be ticked. With no table under the point (no box to
  find), the click is an ordinary one. `hitTest`/`mouseDown` claiming the click are unchanged.

### Verified in the harness, after the fix

Automated probe (box points from the column's `frameOfCell` and `TickBoxLayout.box`, where the cell draws; hit test
through the window's frame view; mouse-down delivered to the view hit), old code against new:

```
OLD  c3 r0 boxPt=(518.0, 264.0) canTick=true  hit=NSBrowserTableView ticked=false
NEW  c3 r0 boxPt=(518.0, 264.0) canTick=true  hit=TickingBrowser     ticked=true
NEW  c3 r2 boxPt=(518.0, 224.0) canTick=false hit=NSBrowserTableView ticked=false   (bad\nname: no box)
```

Every visible tickable row: old 0 of 7 ticked, new 7 of 7. Real clicks on screen, new code:

- `a.txt`'s box: ticked ("1 item ticked, 10 B"; `k` and `Documents` mixed), row not chosen.
- `b.txt`'s name: row chosen (`[0,0,0,1]`), nothing ticked.
- `bad\nname`'s leading area (no box): row chosen (`[0,0,0,2]`), nothing ticked.
- `notes.txt`'s and `b.txt`'s boxes: each mouse-down toggled once and the selection stayed put. (The clicking tool
  sends two mouse-downs per click while the window is key, so each showed two toggles; ten mouse-downs, five toggles,
  the first one swallowed as the window's activating click.)

### What the tests cover, and what they can't

- `TickBoxLayoutTests` (4 tests, written first and seen failing): the box sits at the cell's inset, centred; a click
  anywhere on the drawn box is in the area, for several cell frames; the box's middle is in the area measured from the
  cell and not in one measured from the row (the build 860 numbers); the icon and name are outside it.
- Not covered automatically: that `TickingBrowser` passes the frame the cell is actually drawn in. That needs a real
  `NSBrowser` in a window, and the package can't link AppKit (the agent links it) and the app has no hosted test
  target. It was verified in the harness only, as above.

### Follow-up: two arrows on folder rows (fixed)

Folder rows showed two arrows: a black triangle, which was our cell's (`NSBrowserCell.branchImage`, drawn at the
trailing edge of the cell's frame by `drawInterior`), and the system's chevron, drawn by the column's inset table in
the space beside the cell's frame (the 21.5 pt between the cell's 191.5 pt and the row's 229 pt). The cell no longer
draws one. With fake data in the harness the system's chevron showed exactly once on every folder row: in light and
dark appearance, unselected (Music, Projects), selected in a column without focus (grey, Documents) and selected with
focus (emphasised, white on blue, Projects). It also showed on a folder's row before its column was ever opened. A
file's size and date end at the cell's trailing edge, so they stop before the arrow's space and don't meet it; folder
rows have no size or date.

## Job 2: "Show restic Commands" leaves the window body

- The disclosure is gone from `RestoreFilesView`. The commands are `RestoreCommandsSheet` (`App/RestoreCommandsSheet.swift`,
  new; `xcodegen generate` run), a sheet on the Restore Files window titled "Restore from Terminal": the same intro,
  commands, Copy/"Copied", paste-problem sentences, folder-placeholder note, "Hold Option…" line, Show Passwords and
  Keys, and the problem line, in a scroll view (200–560 pt tall), then Done (`.defaultAction`, Return) with Esc closing
  it (`dismissesOnEscape`, as the app's other sheets).
- `OptionKeyMonitor` moved from the window body to the sheet: while the sheet is open its window is the key window and
  gets the Option key, and the secrets go back to dots when the sheet closes (`SecretReveal.resignedKey`). After Touch
  ID or the login password, `OwnerAuthentication.confirm` makes the window key and then its attached sheet, so a reveal
  waiting for the key window (`KeyWaiter`) carries on.
- Follow-up (security): closing the sheet resets the reveal in the model. `commandsShown` going false (Done, Return,
  Esc, or anything else that closes it) calls `SecretReveal.closed()` (new; the same as `resignedKey`: `kept`,
  `peeking` and `isKey` all false) and `KeyWaiter.resignedKey()`. `closed` rather than `reset` because `reset` leaves
  `isKey` true, so a reveal whose secrets arrived after the close (fetched while it closed) would still have kept
  them for the next opening. Test first: `SecretRevealTests.closingTheSheetHidesThemAndALateApprovalKeepsNothing`
  (seen failing to compile, then passing). The model itself isn't in the package (it needs the agent supervisor), so
  the `didSet` is verified by build and reading only.
  Did the earlier sheet code leak a kept reveal across a close? Not in what was observed. `resignedKey()` already
  clears `kept`, `peeking` and `isKey`. A harness sheet with `OptionKeyMonitor` on it, closed with Done while key,
  logged `Done` → binding false → `onResignKey` → `onDisappear`, so the resign notification arrived before teardown
  and the reveal would have been cleared. A kept reveal also needs the sheet to be key, and any loss of key clears it.
  What it relied on was that order: if the content were torn down before the notification (`stop()` removes the
  observers and calls no `onResignKey`), a kept reveal would have survived to the next opening. Now it can't.
  (The disclosure before it did keep a shown reveal across collapsing and expanding while the window stayed key.)
- Opening it: `model.commandsShown` (now "the sheet is open"). "Show restic Commands…" on a backup's context menu
  (`List.contextMenu(forSelectionType: String.self)`) calls `RestoreFilesModel.showCommands(for:)`, which chooses that
  backup and opens the sheet, since the commands restore the backup chosen. A harness check with real right-clicks
  showed `forSelectionType` hands over the row right-clicked (`["c"]` while `b` stayed chosen), and the menu shows.
  The row also has the VoiceOver action "Show restic Commands" (`accessibilityAction(named:)`): the accessibility tree
  showed the list's rows offer no menu to VoiceOver (only the list has AXShowMenu), and with the action added the row's
  element lists it as a custom action.
- When a backup's contents can't be read, the line by Restore reads "Until they can be read, restic can restore this
  backup from Terminal." with a "Show restic Commands…" button beside it (`RestoreBrowser.restoreNote`,
  `restoreNoteOffersCommands`, `showCommandsTitle`; `RestoreBrowserTests` updated first and seen failing).
- Main menu: `App/MainMenu.swift` has only the app, Edit, Window and Help menus with standard items; nothing added.
- Documentation: README (the line by Restore, and where the commands are), CHANGELOG `[Unreleased]`, the release
  checklist's step that opens the commands, the UI design note's Restore Files entry, and an "As built" note in the
  browse design. The 8 Dec restore-in-app design and plan are left as written (historical).

## Results

- `swift test --filter "RestoreBrowserTests|TickBoxLayoutTests|RestoreCommandsTests|SecretRevealTests|BackupTreeTests"`:
  `Test run with 95 tests in 5 suites passed`.
- Full `swift test` for the package (both jobs in the tree): `Test run with 1707 tests in 120 suites passed after
  25.539 seconds with 1 known issue.` and `Test run with 584 tests in 39 suites passed after 473.997 seconds.`
- Debug build: `** BUILD SUCCEEDED **`. `scripts/ci.sh` not run (the caller runs it).

## For the owner's hand check

1. Tick boxes in the columns: a click on a box ticks without choosing the row or opening the folder, in every column,
   including after scrolling a long folder and after scrolling the columns sideways; a click on the name or icon
   chooses the row; a row without a box chooses on click; tooltips, Space, Return and VoiceOver's Tick action as before.
2. Right-click a backup that isn't chosen: Show restic Commands… chooses it and opens the sheet with its ID in the
   restore commands.
3. The sheet: Copy and "Copied", Show Passwords and Keys (Touch ID once per window opening), holding Option while the
   sheet is open, the secrets back to dots after closing (Done, Return and Esc each) and reopening, Done, Return and Esc; after the Touch ID prompt
   the sheet is key again and the reveal completes.
4. A backup whose contents can't be read (for example with the repository unreachable): the new line and its button.
5. VoiceOver on a backup row: the Actions rotor lists "Show restic Commands". Keyboard only, without VoiceOver: no way
   to open the context menu was found; the sheet is reachable by keyboard only through the button when contents can't
   be read. Say whether that is enough.
6. Folder rows: one arrow, the system's (above).

## After the report: the Release build (9 Dec 2026)

`scripts/ci.sh` failed at "Build Release (unsigned)" on 43db970: swift-frontend crashed in whole-module optimisation
"While deserializing SIL function" `TickBoxLayout.clickArea(inCellFrame:)`, inside the compiler's modularisation-error
path. `TickBoxLayout.swift` imported only Foundation and used `CGRect`; the app sees `CGRect` through CoreGraphics.
Importing CoreGraphics in that file by name made the Release build succeed. Debug builds and `swift test` never showed
it, which is why the subagent's checks passed.

## After the report: a crash on unticking "Show hidden items" (9 Dec 2026)

Owner's hand check of build 861: unticking "Show hidden items" crashed the app. The crash log shows `EXC_BAD_ACCESS`
in `objc_retain`, called from `-[NSButtonCell drawWithFrame:inView:]`, called from
`RestoreBrowserCell.drawInterior` (the shared checkbox cell's draw). Cause: `NSCell.controlView` is declared `assign`
in NSCell.h, so the one checkbox cell shared by every row kept an unretained pointer to the last column it drew in;
`loadColumnZero()` (run when hidden items are shown or not) frees the columns, and the next draw touched the dead
view. Fix: the cell's `controlView` is cleared after each draw. Not reproduced before the fix and not covered by an
automated test (it needs a real browser in a window); the diagnosis rests on the crash log and the header.
