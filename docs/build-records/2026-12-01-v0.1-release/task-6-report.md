# Task 6 report: Create Diagnostic Report

Commit: `327106d Create Diagnostic Report: a zip of the logs, crash files and plans, with secrets absent and file names said to be there` (branch `v0.1-release-items`, not pushed).

## What was implemented

- `RestoreyCore/Sources/RestoreyCore/App/DiagnosticReport.swift` (new): the brief's interface (`days`, `issuesURL`,
  `alertTitle`, `alertBody` verbatim, `defaultFileName`, `redact`, `Entry`, `entries`, `PlansExtract`), plus:
  - `PlansExtract.init?(status:history:)`: nil when the status, its network settings or the history is missing, so the
    flow has no decision of its own.
  - `summary(diagnostics:model:macName:)`: Copy Diagnostics' text, then "Mac model: …" and "Mac name: …". Copy
    Diagnostics' text already has both versions and the macOS version, so they aren't repeated.
  - The words: `menuItemTitle` ("Create Diagnostic Report…", which both the Help menu and `GeneralAction` read),
    `createButtonTitle`, `savedTitle`, `openIssuesButtonTitle`, `failedTitle`, and the `plans.json` "unavailable" sentence.
  - `redact`: puts `~` for the home folder, but only where the home path ends a path component (`/Users/samantha` is
    left alone). It removes user-info per URL token: a token is `://` plus the text after it up to whitespace, and
    everything after `://` up to and including the token's last `@` is removed. This fails closed the same way as Task
    5's mask. Text without `://` is unchanged.
  - `entries`: lists files with `lstat`, so only plain files and plain folders count. It reads with
    `O_NOFOLLOW|O_NONBLOCK` and then `fstat`s, so a link or FIFO swapped in after the listing is never followed or
    waited on. It takes `agent.log`, `app.log` and their rotated files (`agent.log.N`, the names `AppLog` uses). A run
    log's age comes from the UTC stamp in its name. Any bytes that aren't UTF-8 are replaced with U+FFFD. `plans.json`
    is encoded with `.withoutEscapingSlashes`, so `redact` sees every `://`; the history is cut to records started in
    the last 14 days.
- `App/Diagnostics/DiagnosticReportFlow.swift` (new, `@MainActor enum`): the steps run in this order.
  1. An informational alert with "Create Report…" and "Cancel".
  2. An `NSSavePanel` opening in Downloads, with the default name and `.zip`.
  3. The history, via `connection.history(nil, timeout: 5 s)`. `PlansExtract` is built from
     `status ?? lastKnownStatus` and that history.
  4. The summary, from `StatusItemController.diagnosticsText`, `hw.model` and `Host.current().localizedName`.
  5. Off the main actor: the entries are written into a new 0700 staging folder in the temporary directory, zipped with
     `/usr/bin/ditto -c -k --keepParent` (run with `Process`, no shell, stderr to a file, exit status checked), and the
     zip is moved into place. The staging folder is removed in a `defer`. The destination is only touched by the final
     move.
  6. The file is revealed in Finder, then a "The report is saved." alert offers "Open GitHub Issues" and "Done".

  Any failure shows one alert with the reason.
- `App/StatusItemController.swift`: `content` and `diagnostics` are now `static`, and a new
  `static func diagnosticsText(_:)` is used by both Copy Diagnostics and the report (no duplicated construction).
- `App/AgentConnection.swift`: `history(_:timeout:)` takes a time limit, defaulting to the old 10 s.
- `App/MainMenu.swift`, `App/RestoreyApp.swift`: "Create Diagnostic Report…" sits below "Restorey Help", through
  `MenuActions`. It is dimmed when there is no supervisor (a copy outside /Applications).
- `App/Settings/GeneralPane.swift`, `SettingsGeneral.swift`: `GeneralAction.createDiagnosticReport` is the second
  button in the Logs row, run through `GeneralActionRunner`.
- Documents:
  - README "Using Restorey": the General bullet, and a new paragraph that quotes the alert's words and lists what the
    zip holds.
  - README "Menus and windows": the Help item.
  - UI design §6.1 and the §8 Help-menu sentence.

## Tests (Swift Testing), with TDD evidence

`DiagnosticReportTests` has 13 tests:
- the brief's eight
- `aLogThatIsNotUTF8IsKeptWithItsBadBytesReplaced`
- `theExtractNeedsTheStatusAndTheHistory`
- `theSummaryIsCopyDiagnosticsWithTheMac`
- `theAlertSaysWhatTheReportHolds`
- `userInfoIsRemovedFromEveryURL`, which covers two URLs on one line and passwords holding `/`, `?` and `#`

`SettingsGeneralTests.theLogsRowCreatesADiagnosticReport` covers the button title.

**RED 1**
- Command: `swift test --package-path RestoreyCore --filter "DiagnosticReportTests|SettingsGeneralTests"`
- Output: `DiagnosticReportTests.swift:48:83: error: cannot find type 'DiagnosticReport' in scope` (and so on).
- Expected because no implementation existed yet.

**First run after implementing**: one failure, `itHoldsTheLogs…: decodePlans(...) == Self.extract()`. This was a test
bug. Each call to the fixture made a new plan UUID, and its source sat under the fixture home, so it rightly came back
as `~/Documents`. I fixed the test, not the code.

**RED 2** (summary)
- Output: `error: type 'DiagnosticReport' has no member 'summary'`.

**GREEN**
- Command: the same focused filter.
- Output: `Test run with 19 tests in 2 suites passed after 0.008 seconds.`

**Mutation checks.** Each was reverted and the code was confirmed restored afterwards.

| Mutation | Tests that failed |
|---|---|
| User-info removal off | `userInfoIsRemovedFromEveryURL`, `everyEntryIsRedacted`, `noKindOfSecretSurvives` |
| `lstat` replaced by `stat` | `aLinkInTheLogsFolderIsNeverFollowed` |
| The agent's redactor given no secrets, in the test | `noKindOfSecretSurvives` (8 issues) |
| Run-log age check off | `itHoldsTheLogs…` |

Performance probe (temporary, not committed): `redact` on 10 MB of log text took 0.59 s in a debug build.

## Final `scripts/ci.sh`

```
Test run with 498 tests in 33 suites passed after 436.663 seconds.   (RestoreyCore)
...
** TEST SUCCEEDED **  (hosted tests, 7 tests in 3 suites)
==> All CI checks passed
exit 0
```
No unrelated test failures. The Debug build shows no new warnings; the two warnings it prints are pre-existing, in
`ScheduleControls.swift` and `AgentState+Events.swift`.

## Files changed

- New: `RestoreyCore/Sources/RestoreyCore/App/DiagnosticReport.swift`,
  `RestoreyCore/Tests/RestoreyCoreTests/App/DiagnosticReportTests.swift`, `App/Diagnostics/DiagnosticReportFlow.swift`
- Modified:
  - `App/AgentConnection.swift`
  - `App/MainMenu.swift`
  - `App/RestoreyApp.swift`
  - `App/Settings/GeneralPane.swift`
  - `App/StatusItemController.swift`
  - `RestoreyCore/Sources/RestoreyCore/App/SettingsGeneral.swift`
  - `RestoreyCore/Tests/RestoreyCoreTests/App/SettingsGeneralTests.swift`
  - `README.md`
  - `docs/superpowers/specs/2026-11-12-restorey-v0.1-ui-design.md`

## Self-review findings (fixed before the commit)

- A first draft of `MainMenu.install` merged "can" and "run" into one closure, which left a muddled comment. It is now
  two closures, `canCreateDiagnosticReport` and `createDiagnosticReport`, matching the Settings pair.
- The title "Create Diagnostic Report…" was written out twice. It is now one constant, `DiagnosticReport.menuItemTitle`.
- My new lines over about 122 characters are wrapped. The repository has no linter, and existing files already exceed
  120.

## Concerns / notes

- **Not exercised live.** The menu item, both alerts, the save panel, the `ditto` zip, the move into place and the
  Finder reveal have only been compiled (the Debug and Release builds in `ci.sh`). No app was installed or launched.
- **Rotated logs aren't filtered by age.** As the brief lists, `agent.log.N` and `app.log.N` are included whatever
  their age, and `agent.log` itself can hold lines older than 14 days. The alert's "logs from the last 14 days" is
  therefore approximate for those files; the run logs and history are cut exactly.
- **README apostrophes.** The README prose keeps the surrounding straight apostrophes ("plan's"), to match the text
  around it. The quoted alert copy keeps the brief's ’.
- **Mac name.** The name used is `Host.current().localizedName`, the computer name (for example "Sam's MacBook Pro").
  The alert discloses this ("this Mac's name").
- **Second report while one is being made.** Starting a second report while one is being written isn't prevented: the
  alerts and panel are modal, but the gather-and-zip stage isn't. Two reports to two files is harmless.
- **Restore mishap during mutation testing.** I briefly wrote a backup to `/tmp`, and one restore step failed silently
  because the file was untracked. I caught it, restored from the backup, checked the restored lines, and removed the
  backup. The committed code is the reviewed version, and CI ran on it.

## Fix round 1 (review: six small fixes)

Commit: `6d358f7 Diagnostic report: old rotated logs left out, staging on the destination's volume, why the plans are missing, no AppleDouble entries`

What changed:

1. **Old rotated logs.** `entries` now leaves out a rotated `agent.log.N` or `app.log.N` whose own modification date
   (from `lstat`) is before the 14-day cutoff. The current `agent.log` and `app.log` always go in.
   - New test: `aRotatedLogOlderThanFourteenDaysIsLeftOut`. It sets modification dates: the current logs are 30 days
     old and present; the rotated files 2 days and 14 days minus 1 minute old are present; those 15 and 20 days old are
     absent.
2. **Staging on the destination's volume.** The flow now stages in
   `FileManager.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: <destination's folder>, create: true)`.
   - I pass the folder rather than the file because the file may not exist yet.
   - The staging folder is set to 0700 and removed in a `defer`.
   - The final step (`replaceItemAt` or `moveItem`) is now a rename within one volume.
   - The doc comment is corrected: it now says a failure leaves no partial file at the destination because only that
     same-volume rename touches it, and that a file being replaced stays as it was until then.
3. **Why the plans are missing.** New `DiagnosticReport.PlansUnavailable` enum, with cases `.noAnswer` and
   `.settingsUnreadable`, and `init(status:)`: a status present but with nil `network` gives `.settingsUnreadable`;
   anything else gives `.noAnswer`.
   - `entries` gains `unavailable: PlansUnavailable = .noAnswer`, so existing callers are unchanged.
   - `.settingsUnreadable` writes `{"unavailable": "Restorey’s settings couldn’t be read, so the plans aren’t included."}`.
   - New tests: `withUnreadableSettingsThePlansSaySo` and `whyThePlansAreMissingComesFromTheStatus`. The existing
     `withoutTheAgentItStillHoldsTheLogs` still checks the no-answer sentence.
4. **Mac name.** The summary now uses `ProcessInfo.processInfo.hostName` instead of `Host.current().localizedName`.
5. **Secret test can't pass on empty files.** `noKindOfSecretSurvives` now checks that the non-secret part of each
   careless line reached the files:
   - `agent.log` and the run log each contain `password=`, `AWS_ACCESS_KEY_ID=`, `AWS_SECRET_ACCESS_KEY=`,
     `B2_ACCOUNT_KEY=`, `pinging https://hc-ping.com/` and `opening rest:https://host/repo`.
   - `app.log` contains the last two.
6. **No AppleDouble entries.** `ditto` is now run with `-c -k --norsrc --noextattr --keepParent`. I checked the flag
   spellings in `man ditto`, which says "--noextattr Do not preserve extended attributes (requires --norsrc)".
- README "Using Restorey" is updated where it had become inaccurate (rotated files; `plans.json` says which reason).
  The UI design needed no change.

**RED**
- RED 1 (compile). Command: `swift test --package-path RestoreyCore --filter DiagnosticReportTests`. Output:
  `error: type 'DiagnosticReport' has no member 'PlansUnavailable'` and `error: extra argument 'unavailable' in call`.
- RED 2 (runtime, after item 3 was implemented and before item 1):
  `Test aRotatedLogOlderThanFourteenDaysIsLeftOut() recorded an issue ... Expectation failed: Set(entries.keys) == [...]`,
  then `Test run with 16 tests in 1 suite failed ... with 1 issue.` This was expected, because rotated files were still
  included whatever their age.
- The item 5 markers are a strengthening of an existing test, so I checked them with mutations instead (both reverted):
  - The writers wrote only `"x"`: 14 issues, for example `Expectation failed: text.contains(marker)` and
    `app.contains("pinging https://hc-ping.com/")`.
  - The writers wrote nothing: it failed on `entries["agent.log"]`.

**GREEN**
- `swift test --package-path RestoreyCore --filter DiagnosticReportTests`: `Test run with 16 tests in 1 suite passed after 0.010 seconds.`
- `xcodegen generate --quiet && xcodebuild ... -configuration Debug ... CODE_SIGNING_ALLOWED=NO build`: `** BUILD SUCCEEDED **`
  (exit 0), with no errors or warnings in the changed files.
- Not run this round: the full `ci.sh`, as instructed.

**Concerns:**
- **Not tried in the running app.** The staging folder, the `ditto` flags and the rename have still not been run in the
  real app.
- **Where the staging folder goes.** For a destination on the home volume, macOS puts the item-replacement folder under
  its own temporary items, which is still the same volume.

## Fix round 2 (re-review: item 4 not fixed, one minor)

Commit: `8c2fa78`, "Diagnostic report: the Mac's name from the system configuration store, read off the main actor; the staging comment says what's guaranteed". Only `App/Diagnostics/DiagnosticReportFlow.swift` changed.

What changed:
- **Mac name.** The new `macName()` reads `SCDynamicStoreCopyComputerName(nil, nil)` (SystemConfiguration), the
  Computer Name.
  - I checked the SDK header (`SCDynamicStoreCopySpecific.h`): `CFStringRef __nullable SCDynamicStoreCopyComputerName(SCDynamicStoreRef __nullable store, CFStringEncoding * __nullable nameEncoding)`.
    A NULL store means a temporary session; the result must be released. The header is
    `CF_IMPLICIT_BRIDGING_ENABLED` and the function follows the Copy rule, so Swift imports it as a managed `CFString?`
    and no manual release is needed.
  - If that returns nil or an empty name, it falls back to `gethostname`, and then to "unknown".
  - `macName()` and `macModel()` are now `nonisolated` and called inside the `Task.detached` that builds the report.
    Only `StatusItemController.diagnosticsText` (main-actor state) is still read on the main actor.
  - The false comment about `hostName` is gone. The new doc comment says only that the name comes from the system
    configuration store with a temporary session, not a network lookup.
- **Staging comment reworded.** It now says the staging folder is where the system places replacement items for the
  destination, normally on its volume, so the final step is normally a rename. Where it isn't, the move is a copy, and
  a copy that fails part-way can still leave a partial file.
- **Linking.** No `project.yml` change was needed. Swift's automatic linking linked the framework:
  `otool -L .../Release/Restorey.app/Contents/MacOS/Restorey` lists
  `/System/Library/Frameworks/SystemConfiguration.framework/Versions/A/SystemConfiguration`.

Commands and output:
- `swift test --package-path RestoreyCore --filter DiagnosticReportTests`: `Test run with 16 tests in 1 suite passed after 0.009 seconds.`
- `xcodegen generate --quiet`, then the Debug build
  (`-derivedDataPath build/DerivedData-unsigned CODE_SIGNING_ALLOWED=NO build`): exit 0, `** BUILD SUCCEEDED **`.
- The Release build (`-configuration Release -derivedDataPath build/DerivedData-release-unsigned CODE_SIGNING_ALLOWED=NO build`):
  exit 0, `** BUILD SUCCEEDED **`.
- Neither build has errors or warnings about the diagnostic report or SystemConfiguration.

Concern: as before, this has not been run in the real app.
