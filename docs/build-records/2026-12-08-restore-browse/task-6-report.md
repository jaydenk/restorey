# Task 6 report: the window

Status: DONE_WITH_CONCERNS. Commit: 6c9e8db `Restore Files browses the chosen backup: columns, ticks and search`

## What changed

### `RestoreyCore/Sources/RestoreyCore/App/RestoreBrowser.swift` (new, pure, Sendable)

It holds the tree, the columns, the ticks and the search state. It has no SwiftUI or AppKit.

- `Contents`: `.reading`, `.ready(BackupTree)` or `.unavailable(String)`.
- State: `snapshotID`, `columns`, `chosenFile`, `ticks`, `dropped`.
- Each column's children are cached when the column opens, so the views never call `children(of:)` per render.
- Changing backup:
  - `backupChanged(to:)` holds the ticks and the open place as paths. It keeps an earlier hold if the backup in between never arrived, and clears the search results but keeps the search text.
  - `arrived(_:for:)` ignores a snapshot ID that is no longer chosen. Otherwise it carries the held ticks and records how many were dropped. It opens at the held place, or the nearest folder above it that this backup has. With nothing held it opens at home if the tree has it, otherwise at the top.
  - `failed(_:for:)` also ignores stale IDs. `retry()` goes back to reading.
- Columns: `open(_:)` opens a folder as the last column, or marks a file in its folder's column.
- Ticks: `toggle(_:)` ticks or unticks a row. `summary` reads like "3 items ticked, 30 B". `droppedText` reports what didn't carry over.
- `selection(snapshotID:)` gives the restore selection or a problem:
  - `.noBackup`: no contents, or a different backup's.
  - `.nothingTicked`.
  - Everything ticked: empty paths.
  - `.tooManyItems`: over `itemLimit` or the pattern byte limit.
- Rows:
  - `row(_:format:)` builds one row lazily: name, kind, size and date for files, tick state, `canTick`, `cantTickReason`, `isOpen`, and the VoiceOver label (for example "notes.txt, file, 4 B, ticked").
  - `rows(in:format:)` is for tests.
  - `RowFormat` holds the date formatters, built once per opening.
- Search:
  - `searchText` (clearing it clears the results).
  - `search(_:_:)` asks the tree for `searchLimit + 1` = 501 results, so it can tell when it is capped.
  - `searchFound(_:for:in:)` is applied only for the current text and backup.
  - `searchRow` / `searchRows`, `searchCapped`, `searchCappedText`.
  - `reveal(_:)` clears the search and shows the item in the columns.
- Text: `progressText(_ IndexProgress?)`, `unavailableText`, and `sentence(for: SnapshotIndexError)`.

### `RestoreForm.swift`

- The `What` enum (the old radio) is removed. The browser replaces it.
- In the path field, `/` now means everything (an empty-paths selection).
- New problems: `.nothingTicked` (no sentence) and `.tooManyItems` (the brief's sentence, with curly apostrophes).

### `App/RestoreFilesModel.swift`

- Holds `browser`, which is reset when the plan changes.
- `loadContents()`, run by the view's `.task(id: snapshots.selectedID)`:
  - bumps a generation counter and cancels the window's outstanding read first (`cancelIndexing`, only if `windowReads > 0`);
  - calls `indexSnapshot` with `itemCount`;
  - reads the file with `readPacked` and builds `BackupTree` in a `Task.detached` (never on the main actor);
  - applies the result only if the generation still matches. The browser also checks the snapshot ID.
- `close()` and a plan change call `stopReadingContents()`.
- `retryContents()` is for Try Again.
- The search setter debounces 250 ms, searches in a detached task, and applies only the newest result. Text typed while contents were loading is searched once they arrive.
- The restore selection comes from the browser when contents are ready, otherwise from the path field. Restore stays disabled while a restore is running, as before.

### `App/RestoreBrowserView.swift` (new)

- A search field and the summary.
- Columns are in a horizontal `ScrollView`. Each column is a 240 pt `List` whose selection is bound to `open`. The view scrolls to the deepest column.
- Search results are one bordered `List` with their own selection. Return or a double-click reveals the item (`contextMenu(forSelectionType:primaryAction:)`) and Space ticks it.
- Rows:
  - The tick box is an SF Symbol button: `checkmark.square.fill`, `square` or `minus.square.fill`.
  - A name that can't be ticked has no box, with `.help` and an accessibility hint saying why.
  - Each row has a kind icon, a size and date for files, and a chevron for folders.
  - VoiceOver reads the row as one element, with a Tick/Untick accessibility action.
- Keyboard in the columns: up/down are the List's own; `onMoveCommand` handles right (into the folder, first child chosen, focus moves) and left (back a column); `onKeyPress(.space)` ticks; `onKeyPress(.return)` goes into the folder.

### `App/RestoreFilesView.swift`

- The window is 760 pt wide (was 600).
- The radio is gone. "What to restore" shows one of: the browser; a spinner and progress line while reading; or the unavailable sentence with a Try Again button.
- The path field shows only while the browser can't show the contents. Its note now also says "/ restores everything in the backup."

## Tests

`RestoreBrowserTests` (27 tests, written first and run red as compile failures) covers:
- opening at home, or at the top when home is absent;
- opening a folder truncates the deeper columns; choosing a file marks it;
- nothing happens before the contents arrive;
- row size and date text (this year vs other years);
- VoiceOver labels, including the "can't be ticked" row;
- tick states and the summary;
- carrying to another backup: place, ticks and dropped count, the nearest existing folder, holding through a backup that never arrives, everything carrying as everything, and choosing the same backup again;
- ignoring stale arrivals and failures by snapshot ID;
- selection for nothing, one, several, everything, too many (1,001 roots), another backup, and no contents;
- each progress sentence, including the "about" rounding, a count past the expected total, and another backup's progress;
- failure and retry, and the sentence for an index read error;
- search: results with folders, ticking in results, revealing, only the newest text or backup applied, the cap at 500 with its line, and a backup change clearing results.

`RestoreFormTests` has the What-based tests replaced: `/` means everything, plus the new problems.

Results:
- `swift test --filter "RestoreBrowserTests|RestoreFormTests|RestoreSnapshotListTests|BackupTreeTests|RestoreTextTests"`: `Test run with 71 tests in 5 suites passed after 5.609 seconds.`
- xcodebuild Debug: `** BUILD SUCCEEDED **`, with no warnings in the changed files.

The first green run had two failures. Both were fixture mistakes on my side: ticks roll up into a folder, and into the top, when every child is ticked. I fixed the fixtures, not the code.

## Decisions the brief or design didn't settle

- **`Contents.reading` has no payload.** The progress is read from `supervisor.lastKnownStatus?.indexing` when the line is shown (`progressText(_:)`). This keeps one source of truth instead of pushing every status into the browser.
- **Held ticks are kept as paths, not the old tree.** The old tree can be about 100 MB. Dropped counts match `Ticks.carried`'s rule: a path that is missing or can't be ticked counts as dropped.
- **A different plan starts a fresh browser.** It is another repository, so no ticks or place carry over.
- **`failed` takes the snapshot ID** (`failed(_:for:)`), so the stale-answer rule applies to failures too.
- **`RestoreBrowser(home:locale:)` stores the locale**, so `summary`, `droppedText` and `progressText` need no parameters.
- **Rounding of "about":** two significant figures (85,321 shows as "about 85,000"), and millions to one decimal ("1.4 million", "2 million"). Below 100 the exact number shows. If the read count passes the expected total, the line shows the count only.
- **Summary wording:** "N items ticked, size". N counts every entry covered, including what is inside ticked folders. With nothing ticked it says "Nothing ticked".
- **Dropped sentence:** "1 ticked item isn’t in this backup, so it was left out." / "N ticked items aren’t in this backup, so they were left out." It shows until the next change of backup.
- **Control characters in names** show as Control Pictures (`␊`), DEL as `␡`, and C1 controls as `�`, so each row stays on one line.
- **A name that can't be ticked but sits under a ticked folder** is read by VoiceOver as "restored with its folder".
- **Search folders are shown from `~`** ("~/Documents").
- **Results stay up while a newer search runs**, to avoid a blank list on every key. Only results for the current text are ever applied.
- **Choosing a search result reveals it in the columns and clears the search.** In the results list, a single selection doesn't leave the list; Return or a double-click does.
- **The path field's fallback for everything is `/`.** Without it, a restore of everything would be impossible while the contents can't be read.
- **Return no longer triggers "Restore to Downloads" while the browser shows.** A key equivalent fires before the list sees the key, so Return could start a restore by accident. With the path field showing, Return still restores.
- **Try Again is offered when the contents are unavailable.** Choosing the same backup again is ignored, so this is the only way to read again.
- **The tick box is an SF Symbol button**, not an `NSButton` with `allowsMixedState`. The box itself is hidden from accessibility; the row speaks for it.

## Untested view code (built, never seen running)

- All of `App/RestoreBrowserView.swift`:
  - layout and scrolling to the last column;
  - List selection driving `open`;
  - focus moving between columns with `@FocusState` and `onMoveCommand`;
  - Space and Return in the columns and in the results;
  - the double-click primary action;
  - the tick button inside a List row;
  - help tooltips and accessibility actions.
- The restore section of `RestoreFilesView` and the 760 pt window size.
- The model's async flow:
  - the `indexSnapshot` → detached read → apply chain;
  - cancelling on backup change, plan change or close;
  - the generation checks;
  - the debounced search task.

  The rules these rely on (stale snapshot IDs, stale search text) are tested in `RestoreBrowser`, but the wiring is not.

## Concerns

- **Key handling is unverified.** Whether an `NSTableView`-backed SwiftUI `List` passes left/right arrows to `onMoveCommand`, and Space/Return to `onKeyPress`, has not been tried. Type-select could swallow Space after a letter is typed. Someone needs to check by hand: arrows between columns, Space, Return, and VoiceOver reading the rows.
- **The tick button may compete with row selection.** In a selectable List, a click on the box might also select the row, which opens the folder. That may be acceptable, but it hasn't been seen.
- **Old searches aren't stopped.** A cancelled search task's detached `tree.search` runs to the end, about 0.06 s optimised and up to about 2 s in Debug. The 250 ms debounce limits how many pile up, but fast typing in a Debug build on a huge backup can still queue several.
- **The window's height grows by roughly 300 pt.** That is the 280 pt browser plus the search row, inside a window sized to its content. It is not checked against small screens.
- **No README, CHANGELOG or UI design note changes.** The plan gives those to Task 7.
