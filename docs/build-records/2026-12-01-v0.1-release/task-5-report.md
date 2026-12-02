# Task 5 report: Copy as restic Command

Commit: `04c4ed1` Copy as restic Command: the plan's backup for Terminal, secrets as placeholders (branch `v0.1-release-items`).

## What was implemented

- **`ResticCommandText.backup(plan:invocation:resticPath:appVersion:resticVersion:)`** (new,
  `RestoreyCore/Sources/RestoreyCore/App/ResticCommandText.swift`). It turns `makeInvocation(.backup, …)`'s
  invocation into shell text, in this order:
  - line 1: `# Restorey <v> (restic <v>): the backup of “<name>”`. Line breaks and control characters in the name
    become spaces, so a name can't end the comment and inject a command.
  - `export RESTIC_REPOSITORY=…`, with user-info masked: `<user>:<password>@`, or `<user>@` for a user with no
    password (a token). The authority is read the way Go's `net/url` reads it: the last `@` before the first `/`
    after `://`. The address is carried in the environment, not in an argument (checked in `makeInvocation`), so the
    masking applies there and the test asserts that carrier.
  - the secrets in `RestoreCommands.variables(plan)` order, each a placeholder: `RESTIC_PASSWORD='<repository
    password>'`, `AWS_ACCESS_KEY_ID='<access key ID>'` and `AWS_SECRET_ACCESS_KEY='<secret access key>'`, and a raw
    plan's own names as `'<value of NAME>'`.
  - these are dropped: `RESTIC_PASSWORD_COMMAND`, `AWS_SHARED_CREDENTIALS_FILE`, `AWS_CONFIG_FILE`, `AWS_PROFILE`
    (it names the profile in Restorey's credentials file) and the three marked-items variables.
  - shown with their values: `RESTIC_PROGRESS_FPS` and `RESTIC_BACKUP_EXCLUDE_XATTR`. Any other variable fails
    closed as `'<value of NAME>'`.
  - when `plan.skipsItemsMarkedNotForBackup` is on, the `#` note line exactly as the brief words it.
  - last line: `shellQuoted(resticPath)` followed by the arguments through `displayQuoted`, with `--json`,
    `--cache-dir <path>` and `--cache-dir=<path>` dropped. They are dropped only before `--`.
  - `displayCommand` is unchanged. Only its doc comment was corrected: it had claimed to be the "Copy as restic
    command" renderer.
- **`bundledResticVersion = "0.20.0-restorey.2"`** (public, in `ResticInvocation.swift`). There was no Swift pin, so I
  added one. A new acceptance test checks it against what the vendored binary's `restic version` prints. Task 6 can
  reuse it.
- **`ResticCommandReply`** (in `Messages.swift`).
- **Agent side.**
  - `AgentState.resticCommand(_:)` does `requireLoaded()` and `requirePlan`, so it gives the same errors as
    `history` and is answered while draining. It then calls the runner.
  - `PlanRunner.resticCommandText(_:)` (new `PlanRunner+CommandText.swift`) builds the context through the same
    construction a backup uses:
    - the base context: `prepare`'s `ResticContext` construction was factored out into `context(credentialsFile:rawEnvironment:)`.
      It is called with no raw values and no credentials file, so no Keychain read and nothing written.
    - folder look-ups: `addFolderLookUps(to:plan:quietly:)` (the repository link target and other file-system mount
      points), now shared with `runStep`.
    - the estimate: `backupEstimate(_:)`, which gives `--no-scan` as a backup would, now shared with `backupSlot`.
    - the upload limit: for a networked plan, `resolveMacWideLimitKiB(testing: false)` with
      `networkedBackupsRunning = networkedUploads.count + 1`. The new `testing` parameter (default true) never starts a
      speed test.
    - no keep or report file. `quietly` keeps the file-system-not-answering lines out of `agent.log` and leaves the
      `loggedStuckLinkCheck` latch alone.
  - `RunnerDependencies.appVersion` defaults to the bundle's `CFBundleShortVersionString`, the same source `hello`
    uses.
  - `AgentXPC.resticCommand` is documented with its neighbours: read-only, answered while draining, refused under a
    config error, and listed in the header's config-error list. `AgentService` uses
    `respond(reply, "resticCommand")` with one info line naming the plan ID. `AgentConnection.resticCommand` has a
    30 s timeout, which covers the two 10 s link look-up deadlines.
- **App.** In `PlanOverviewTab`'s actions row, "Copy as restic Command" sits next to Restore Files… at the leading end.
  - On success the text goes to `NSPasteboard.general` and the caption reads "Copied" for 2 s. A counter means only
    the latest copy resets the caption.
  - On failure, `SeverityText(FormValidation.sentence(error.description))` shows under the row. This is the error
    style the other Settings tabs use; Overview had none of its own.
  - The button is disabled while the agent call is in flight, and has a tooltip.
- **Documents.**
  - README "Using Restorey": the Overview bullet, plus a paragraph on what is copied, the placeholders, its own
    cache, the marked-items note and that only the backup is copied.
  - UI design §6, Overview: a dated paragraph.
  - `TODO.md` (gitignored) updated.

## Tests and TDD evidence

### Group 1: `ResticCommandTextTests` (11 tests: the brief's 10 plus `aLineBreakInThePlansNameStaysInTheComment`)
- RED: `swift test --package-path RestoreyCore --filter ResticCommandTextTests` →
  `error: cannot find 'ResticCommandText' in scope` / `error: Build failed`. This was expected: the type didn't exist.
- GREEN: the same command → `Test run with 11 tests in 1 suite passed after 0.084 seconds.`
- `shReadsBackEveryByte` runs the whole rendered text, export lines included, through `RestoreCommandsTests.sh`, a
  clean `/bin/sh` from a file. The quoted stand-in restic path is swapped for `printf '%s\0'`. The source and
  exclusion contain a space, `'`, `"`, a newline and `é`, and the arguments come back byte for byte, equal to the
  invocation's arguments minus `--json` and `--cache-dir <path>`.

### Group 2: version pin (`ResticInvocationAcceptanceTests.theBundledVersionIsTheVendoredResticsOwn`, `.runsRestic`)
- RED: `swift test --package-path RestoreyCore --filter theBundledVersionIsTheVendoredResticsOwn` →
  `error: cannot find 'bundledResticVersion' in scope`.
- GREEN: `Test run with 1 test in 1 suite passed after 0.432 seconds.`

### Group 3: `CommandTextRunnerTests` (`.runsRestic`, `RunnerFixture`; 5 tests)
- `theCopiedCommandBacksUp`:
  - one runner backup, then a file is added so `--skip-if-unchanged` makes a snapshot.
  - the test takes `resticCommand`'s text and replaces `'<repository password>'` with the fixture's quoted password.
  - the text is run with `/usr/bin/env -i HOME=<fixture home> PATH=/usr/bin:/bin /bin/sh <file>`. The home override
    puts restic's default cache inside the fixture, never the real one.
  - result: exit 0, and `snapshots` lists 2, both on `fixturehost`. The test also asserts the last line starts with the
    vendored restic's quoted path and that the fixture's cache path isn't in the text.
- `aConfigErrorRefusesIt` and `anUnknownPlanRefusesIt`: the same `AgentError` as `history` (`configUnavailable` and
  `unknownPlan`).
- `itWritesNoRunRecordAndStartsNothing`: after the call, all of these are unchanged or empty:
  - the history and the status (sequence number aside)
  - the run-log tree
  - `queues.pendingKeyCount == 0`
  - `runner.networkedCommands` empty
  - no agent info or error lines
- `aNetworkedPlansCommandHasTheLimitAndRunsNoSpeedTest` (extra): on an unmeasured Wi-Fi network there is no
  `--limit-upload` and no test runs. On measured Ethernet, ` --limit-upload 19531 ` appears and still no test runs.
  Mutation check: with `testing: true` it fails three expectations (a test ran and a limit appeared).
- RED: `swift test --package-path RestoreyCore --filter CommandTextRunnerTests` →
  `error: value of type 'AgentState' has no member 'resticCommand'`.
- First run after implementing, 2 failures, both in my tests:
  - the status compare differed only in `sequence`, which every `status()` call bumps. The test now ignores it.
  - `SpeedTester` caches its file after the first read, so the measurement has to be saved before the first call.
    The test was reordered.
- GREEN: `Test run with 5 tests in 1 suite passed after 8.219 seconds.`

Regression run: `swift test --package-path RestoreyCore --filter "ResticCommandTextTests|CommandTextRunnerTests|PlanRunnerTests|ResticInvocationTests"` → `Test run with 125 tests in 3 suites passed after 83.171 seconds.`

## Final `scripts/ci.sh`
```
􀢂  Test run with 1446 tests in 105 suites passed after 29.664 seconds with 1 known issue.
􁁛  Test run with 497 tests in 33 suites passed after 452.405 seconds.
...
** TEST SUCCEEDED **
􁁛 Test run with 7 tests in 3 suites passed after 0.204 seconds.

==> All CI checks passed
exit 0
```
The known issue is `ResticSlotsTests.aTestPastItsLimitIsAnIssueAndIsCancelled`, an existing test that records it on
purpose. After CI had started I made a comment-only reflow in `AgentProtocol.swift`; there were no code changes after
that.

## Files changed
- New: `RestoreyCore/Sources/RestoreyCore/App/ResticCommandText.swift`, `RestoreyCore/Sources/AgentCore/PlanRunner+CommandText.swift`,
  `RestoreyCore/Tests/RestoreyCoreTests/App/ResticCommandTextTests.swift`, `RestoreyCore/Tests/AgentCoreTests/CommandTextRunnerTests.swift`
- Modified: `RestoreyCore/Sources/RestoreyCore/Restic/ResticInvocation.swift`, `XPC/AgentProtocol.swift`, `XPC/Messages.swift`;
  `AgentCore/AgentState+Plans.swift`, `PlanRunner+Session.swift`, `PlanRunner+Steps.swift`, `PlanRunner+Backup.swift`,
  `PlanRunner+SpeedTests.swift`, `RunnerDependencies.swift`; `Agent/AgentService.swift`; `App/AgentConnection.swift`,
  `App/Settings/PlanOverviewTab.swift`; `RestoreyCore/Tests/RestoreyCoreTests/Restic/ResticInvocationAcceptanceTests.swift`;
  `README.md`; `docs/superpowers/specs/2026-11-12-restorey-v0.1-ui-design.md`

## Self-review findings (fixed before commit)
- `displayCommand`'s doc still said it was the Copy-as-restic renderer. Corrected to say it is for run logs.
- Two `.help` and README lines needed rewording or reflowing so inline code isn't split across lines. The
  `AgentProtocol` header comment was reflowed.
- The plan-name injection risk in the `#` header was found during design and is now covered by a test.

## Concerns / decisions for the reviewer
1. **`AWS_PROFILE` is dropped** for S3 plans. The brief names only the credentials and config files. The profile is
   `restorey-<id>`, which exists only in Restorey's credentials file, and restic reads env keys before profiles, so
   keeping it would be pointless. Say if it should stay.
2. **`--no-scan` is kept** when a complete backup exists, as the backup would pass it. That follows the brief's "as
   the agent would run it now" and "changed only as listed".
3. **A user with no password** (`https://token@host`) is masked to `<user>@`. This fails closed, since such a
   user-info is often a token.
4. **The note line appears only when the plan skips marked items.** Otherwise there is nothing to say.
5. **New public `bundledResticVersion`**. The brief says "the pinned restic version" but no Swift pin existed. It is
   tested against the vendored binary.
6. The button hasn't been checked live, as the brief says. Only the CI Debug and Release builds have run.

## Fix report (review round 1): commit `ecf4a3c`

Commit: `ecf4a3c` Copy as restic Command: mask everything up to the address's last @, and show the call reads no secret

### 1. User-info masking now fails closed (`ResticCommandText.maskingUserInfo`)
- **Before:** the user-info ended at the first `/`, so `rest:https://sam:hun/ter@host/repo` was copied unmasked.
- **After:** everything after `://` up to and including the **last `@` anywhere** is masked.
  - **This is stricter than the review asked.** The review proposed "the last `@` before the first `?` or `#`", but
    that rule would still leak a password containing `?` or `#`, such as `sam:a?b#c@host`.
  - `<user>@` is used only when the masked part holds none of `:`, `/`, `?` or `#`, so it can only be a user (the
    token case). Every other case gets `<user>:<password>@`.
- **What happens to an `@` with no user-info:**
  - an `@` in the path (`s3:https://host/bucket/a@b`) or the query (`rest:https://host/repo?x=a@b`) is masked too,
    giving `…://<user>:<password>@b`. That address is wrong, but nothing secret is shown.
  - the old assertion that `rest:https://host/repo@2` stays unmasked was the leak-prone behaviour, so I replaced it.
    The no-user-info case it covered now uses `rest:https://host:8000/repo`, which has no `@` and stays unchanged.
- **New tests:**
  - `aPasswordWithASlashIsStillMasked` covers the `/` case plus a `?`/`#` case. The address reads
    `rest:https://<user>:<password>@host/repo`, and neither `hun` nor `/ter` nor `ter@` appears.
  - `anAtInThePathIsMaskedToo` covers the path and query cases.
- RED: `swift test --package-path RestoreyCore --filter ResticCommandTextTests` → `Test run with 13 tests in 1 suite failed … with 5 issues`. The `/` case had 4 issues (the address line, `hun`, `ter@`, `/ter`) and the path case had 1. The `?`/`#` sub-case already passed under the old code, because its `@` sits before the first `/`.
- GREEN: same command → `Test run with 13 tests in 1 suite passed after 0.082 seconds.`

### 2. `itReadsNoSecret` (`CommandTextRunnerTests`)
- **Fixture change:** `RunnerFixture` now hands the state and the runner a `CountingSecretStore`, a small wrapper over
  the same `InMemorySecretStore` that counts reads. `f.secrets` is still the inner store, so existing tests are
  untouched. The count is exposed as `f.secretReads`.
- **The test:** a raw plan with its own variable `RESTOREY_TEST_VALUE`, its value stored in the Keychain. Calling
  `resticCommand` leaves `secretReads` unchanged. The text has `'<value of RESTOREY_TEST_VALUE>'` and never the value.
- **It passed from the start,** because the code already read no secret. So the RED evidence is a mutation check
  instead.
- RED (mutation): I temporarily added `if case .ready(let session) = prepare(plan) { context = session.context }` to
  `resticCommandText` and ran `swift test --package-path RestoreyCore --filter itReadsNoSecret` →
  `Expectation failed: f.secretReads == before` / `1 test … failed`. Then I restored the file; `git diff` shows it
  identical.
- GREEN: `swift test --package-path RestoreyCore --filter CommandTextRunnerTests` → `Test run with 6 tests in 1 suite passed after 7.636 seconds.`

### 3. Comment at the renderer
A comment above the `RESTIC_REPOSITORY` line now says only the environment carries the address (`makeInvocation`, pinned
by `userInfoInTheRepositoryAddressIsMasked`), so arguments aren't masked.

### Checks
- `swift test --package-path RestoreyCore --filter ResticCommandTextTests` → 13 passed.
- `swift test --package-path RestoreyCore --filter CommandTextRunnerTests` → 6 passed.
- `swift build --package-path RestoreyCore` → `Build complete!`
- The README needed no change: it already says user-info becomes `<user>:<password>`.
