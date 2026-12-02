# Control characters in pasted commands, and `:=` — fix report (2 Dec 2026)

Branch `v0.1-release-items` (PR 7). Base 653985c.

## Commits

- `0e18220` Shell quoting quotes a word holding := …; the paste test pastes two such addresses, and shows its harness
  sees a control character in a folder read as a keystroke by bash and sh
- `ba5ed1a` Copy as restic Command refuses a command holding a control character … one shared check, PasteSafety
- `d09fc30` A new host label, typed repository location or bucket folder can't hold a control character …; setup
  trims a host label's line breaks as Settings does
- `505c991` Restore Files and the recovery kit never offer a command for pasting when its address, host label or a
  secret holds a control character …; the kit's digest is unchanged
- (last) Build record: the control-character item and the := ticket are fixed

## What changed, per item

### Rule: the shared predicate
`RestoreyCore/Sources/RestoreyCore/App/PasteSafety.swift` (new): `PasteSafety.isUnsafe(_:)` (:14) — general category
Cc (U+0000–1F, U+007F, U+0080–9F) or U+2028/U+2029; `unsafeScalar(in:)` (:19); `shown(_:)` (:25) replaces each
unsafe scalar with U+FFFD. All by `Unicode.Scalar`. `oneLine` for the plan name is kept as it was.

### 1. Copy as restic Command refuses
- `ResticCommandText.backup` (`App/ResticCommandText.swift:38-78`) is now `throws(ResticCommandRefusal)` and takes
  the context's look-ups `otherFileSystemMountPoints:` / `repositoryLinkTarget:` (defaulted).
- `refuseUnsafe` (:82-106) checks, in order and only where the command holds them: the plan's sources (after `--`),
  its exclusions (`--exclude=<e>`), the masked repository address, the host label (`--host=`), the mount points and
  the link target (matched by `DefaultExclusions.pattern(forFolder:)` against the rendered `--exclude=`), then every
  kept argument and every exported name / shown value as "an option". A final line-level check (:73-76) refuses any
  rendered line still holding an unsafe scalar (defence in depth; placeholders are fixed text).
- `ResticCommandRefusal` (:162) carries `item` (folder, exclusion, repositoryAddress, hostLabel, mountPoint,
  repositoryLinkTarget, option) and `shownValue` (already `PasteSafety.shown`), and `message`, one sentence per kind,
  e.g. "Restorey can’t copy this plan’s command: the folder “/Users/me/a�b” has a character in its name that a
  terminal would read as a keystroke. Rename the folder, or run the backup from Restorey."
- Agent: `AgentError.commandNotCopyable(ResticCommandRefusal)` (`AgentCore/AgentError.swift:49`, message :82);
  `PlanRunner.resticCommandText` (`PlanRunner+CommandText.swift:12-31`) passes the context's look-ups and maps the
  refusal; `AgentState.resticCommand` doc (`AgentState+Plans.swift:287-295`).
- App: unchanged. `PlanOverviewTab.copyCommand` (`App/Settings/PlanOverviewTab.swift:134-152`) writes the pasteboard
  only on `.success`; on failure it sets `copyProblem = FormValidation.sentence(error.description)`, and
  `AgentCallError.refused(message).description` is the agent's sentence (`App/AgentConnection.swift:20`), shown by
  `SeverityText(copyProblem)` under the button (:128). Nothing is put on the pasteboard.

### 2. Restore Files and the recovery kit
- `RestoreCommands.Command` (`App/RestoreCommands.swift:21-60`) gains `pasteProblem: String?` and
  `revealedDisplayText: String` (init parameters defaulted, so old call sites keep working); `description` / mirror
  are unchanged (title and masked text only).
- `make` (:68-107): the setup command's problem is the address's, else the first secret's (by kind: "the repository
  password", "the key ID", "the secret key", "the value of NAME" — `secretName` :117); commands 2 and 3 get the host
  label's. `text` and `revealedDisplayText` put `PasteSafety.shown` values through the same quoting; `revealedText` is
  byte-for-byte what it was. Sentence (`pasteProblem` :110): "Restorey doesn’t offer this command for pasting: the
  host label “pep�per” has a character that a terminal would read as a keystroke. Type it into Terminal yourself
  instead." `make` never refuses.
- `RecoveryKitDocument.Field.pasteProblem` (`App/RecoveryKitDocument.swift:38-48`); the restore section (:112-119)
  copies each command's problem, and an affected command's `value` is its `revealedDisplayText` (see "Design
  deviations"). Address, password, keys and host label fields are printed as stored.
- App: `RestoreFilesView` (`App/RestoreFilesView.swift:44-55`) shows `revealedDisplayText` when revealed, disables
  Copy for a command with a problem, and shows `SeverityText(problem, severity: .warning)` under it.
  `RestoreFilesModel.copy` (`App/RestoreFilesModel.swift:105-118`) refuses to copy a command with a problem,
  including one found only after the secrets are fetched (the window then shows the sentence).
  `RecoveryKitView` (`App/RecoveryKit/RecoveryKitView.swift:96-101`) shows the sentence under the value and disables
  Copy; `RecoveryKitModel.copy` (:101-104) guards too; `RecoveryKitExport.text` (:111-118) prints the sentence after
  the command.
- **Digest check:** `RecoveryKitDocument.digest(for:)` (`App/RecoveryKitDocument.swift:133-139`, formerly 124-130) is
  untouched (`git diff 653985c -- RecoveryKitDocument.swift` shows only the Field and restore-section edits) and
  hashes only plan facts (ID, address, host label, key accounts, credentialsVersion); nothing added is in it. The
  agent compares it at `AgentCore/AgentState+Plans.swift:205`. Test `theDigestIsUnchangedByPasteProblems` pins the
  digest of a fixed-ID plan with a control character in its host label to the value computed before Field changed
  (`be0749fc…25ff4`). No confirmed kit is invalidated.

### 3. Stop new unsafe values at the source
- `FormValidation.hostLabel` (`App/FormValidation.swift:112-123`): after the existing line-break check, "The host label
  can’t have a tab or another control character in it." Line breaks (incl. U+2028/2029, NEL) keep "must be on one
  line". Stored labels are not migrated; `Plan.validationErrors` is untouched.
- Address fields: the endpoint already refuses a control character (`URLComponents` gives nil → "That endpoint isn’t
  a web address."; tested), the bucket is ASCII-only. Added: `StorageForm.prefixProblem` (`App/StorageForm.swift:
  114-124`) "The folder can’t have a tab or another control character in it." and `repositoryProblem` for an "other"
  location (:140-143) "The repository location can’t have a tab or another control character in it." The folder kind
  (a chosen folder) is not refused; no source folder validation was added.
- Root cause found on the way: setup stored the adopted host label trimmed of `.whitespaces` only
  (`App/Setup/SetupModel+Password.swift:121`) while validation and `PlanEdit` trim `.whitespacesAndNewlines`, so a
  pasted trailing line break passed the form and was stored. Setup now trims as Settings does.

### 4. `:=`
`displayQuoted` (`Restic/ResticInvocation.swift:438-447`) is not bare when the scalar pair `:` `=` occurs. Unit pins
`displayQuotingQuotesAColonFollowedByEquals`; the interactive paste test now also pastes plans with repository
`sftp:nas:=x` and `rclone:remote:=ls` into zsh, bash, sh and fish and checks `RESTIC_REPOSITORY` arrives exactly.

### 6. Documents
README "Copy as restic Command" paragraph (the rule, the sentence, the exact "safe to paste" claim and why it holds),
"Restore Files…" paragraph and "Restoring without Restorey" (new paragraph); UI design §5 Restore Files…, the
Overview's Copy as restic Command, the Storage tab (host label / location / folder refusals), §7 recovery kit;
release design "Copy as restic command" (`:=` and a new "no control characters" bullet). Build record "Open when this
record was written" gained a dated fixed line naming the commits; the other two tickets left open. CHANGELOG
unchanged: no 0.1.0 line was made false.

## RED and GREEN evidence

- **Harness reproduction of the original vulnerability (RED):** a temporary test rendered the then-current text for
  a plan with source `/Users/me/x\u{15}touch injected-h\n` and pasted it through the harness's stdin method:
  `bash --noprofile --norc -i` and `sh -i` both failed `leftInFolder.isEmpty` with `leftInFolder → ["injected-h"]`
  (the transcript shows the restic line erased and `bash-3.2$ touch injected-h` run). Saved in
  `cc-red-harness.txt`. The permanent control test `aControlCharacterInAQuotedFolderRunsACommandInBashAndSh` (hand-
  built text shaped like the old output) passes in bash and sh, proving the harness sees this class; the temporary
  test was removed. Product level: `aPlanWithThatFolderHasNothingToPaste` — refused as `.folder`.
- **`:=` (RED):** `displayQuotingQuotesAColonFollowedByEquals` failed 3 expectations; the zsh paste case failed
  (`zsh: x not found`, `RESTIC_REPOSITORY` wrong for both) — `cc-red-colon-equals.txt`. GREEN after the change in all
  shells and fish.
- **Predicate:** `PasteSafetyTests` failed to compile (`cannot find 'PasteSafety'`), then 4/4 green.
- **ResticCommandText refusals** (folder with ^U+LF, Tab, ESC[201~, DEL, C1, U+2028; exclusion; host label;
  repository address incl. masked user-info not refused; mount point with one file system on/off; link target;
  fallback option for a file type, an unpassed mount point and an env value; unusual-but-safe characters copied
  unchanged): compile RED (`cannot find type 'ResticCommandRefusal'`, extra arguments), then all 28 suite tests green.
  Every pre-existing pinned string is unchanged; `shReadsBackEveryByte` used a folder with a line break, which is now
  correctly refused: it now asserts that refusal and checks byte-for-byte reading with `\`, `$`, a backtick, quotes,
  a space and é instead.
- **Agent** `aFolderWithAControlCharacterRefusesItWithASentence`: compile RED (no `commandNotCopyable`), GREEN: the
  exact sentence, no unsafe scalar in it, no secret read, no run record, no new log file, no speed test.
- **RestoreCommands** (host label; address with ESC[201~; each secret kind incl. a raw variable, the problem never
  containing the value; masked-before-fetch has no problem; description/mirror hold no revealed text; unaffected
  commands unchanged; `sh` reads label/address/secret byte for byte from `revealedText`): compile RED (`no member
  'pasteProblem'`), then green; all existing byte-for-byte tests green.
- **RecoveryKitDocument** (note on every affected command, display-form values, raw values elsewhere, other fields no
  problem; digest pinned): compile RED (`Field has no member 'pasteProblem'`), then green.
- **Forms**: `hostLabelRefusesControlCharacters` 6 failures, `aLocationOrBucketFolderWithAControlCharacterIsRefused` 9
  failures (`cc-red-forms.txt`), then green.

## What a person sees, for an affected plan

- **Copy as restic Command:** nothing goes on the clipboard; under the button, in the error style: "Restorey can’t
  copy this plan’s command: the folder “/Users/me/x�touch injected�” has a character in its name that a terminal
  would read as a keystroke. Rename the folder, or run the backup from Restorey." (Exclusion: "Change the exclusion,
  or run…"; host label / address / option: "Run the backup from Restorey."; mount point: "…where another disk is
  mounted… Rename the disk, or…"; link target: "the folder the repository’s link leads to, “…”… Rename that folder,
  or…".)
- **Restore Files:** the command is listed with each such character as �, its Copy button is dimmed, and a warning
  under it reads "Restorey doesn’t offer this command for pasting: the host label “pep�per” has a character that a
  terminal would read as a keystroke. Type it into Terminal yourself instead." For a secret, the warning appears once
  the secrets are fetched (after Touch ID), naming e.g. "the secret key"; that copy does nothing.
- **Recovery kit:** the same warning under the command with its Copy button off; the printed/PDF kit prints the
  command (display form) followed by the sentence; the Address, Password, keys and Host label fields are printed as
  stored.

## Design deviations and judgement calls

- The kit's `Field.value` for an affected command is `revealedDisplayText`, not `revealedText`: the PDF's text is
  selectable, so printing the raw command would let a person copy the dangerous text from the PDF; the raw values
  stay in the kit's own fields, so no information is lost. Unaffected commands keep `revealedText`.
- Added `Command.revealedDisplayText` so the Restore Files window's revealed view and the kit are also display-safe
  (the design only required the masked `text`).
- The setup trim fix (above) is outside the listed files but is the root cause of one way a control character entered
  a stored host label.

## Concerns

- The refusal sentence is logged by the agent's `respond` ("Refused resticCommand: …"), so a folder path (with U+FFFD)
  reaches agent.log, where the success path logs only the plan ID. The design asked for a sentence "safe to show and
  to log", so this is as intended, but it is a new place folder names are logged.
- The kit's plain field Copy buttons (Address, Host label, Password, keys) still copy raw values; a person pasting an
  address copied from there into a terminal is exposed the same way. Not covered by the design; left as is.
- Adopting a repository whose existing snapshots use a host label with a control character: setup offers only those
  labels in a picker, and the form now refuses such a label, so that group can't be adopted under its own label (a
  line break already behaved that way).
- zsh's `ESC[201~` and the Tab case aren't reproduced in the harness (stdin, no pty, no bracketed paste); they are
  covered by unit tests of the refusal only.
- Full-suite flakes under load in the first CI run: `aPreviewFindsOnlyTheTwoActionsAndChangesNothing` (restic slot
  time limit, exit 130), `aSelfRestartLogsTheRealPingBudget`, `aStuckWalkIsNotJoinedByAnother`; each passed alone.

## Verification
See the reply for the final `scripts/ci.sh` line and PR CI state.

Final `scripts/ci.sh` at `cb1cc90`: "==> All CI checks passed". Pushed `v0.1-release-items`; PR 7's `build-and-test`
checks were pending (running) when this report was written.

## Fix round 1 (FIX_BASE cb1cc90)

Commits: `71f4cc1` (I-1, M-3), `b810cfa` (M-4), `1089680` (M-2), `246846c` (M-1, UTF-8 note), then a build-record
commit. Every test was seen failing first. Output files are next to this report (`cc-fix1-*.txt`).

### I-1: a stored host label no longer blocks saving
- Change: `PlanEdit.hostLabelProblem` (`App/PlanEdit.swift`) returns nil when the field is the saved label, as it is
  or typed back with padding; the rules apply only to a label the user changes.
- Test: `PlanEditTests.aStoredHostLabelWithAControlCharacterDoesntBlockSaving`. A plan stored with `mac\tmini` saves
  a new storage key pair and keeps its label. Changing the label to `mac\u{15}mini` is refused; `mini` and an empty
  label behave as before.
- RED, `swift test --package-path RestoreyCore --filter "aStoredHostLabelWithAControlCharacterDoesntBlockSaving|thisMacNamesPassOverANameWithAControlCharacter"`:
  `Expectation failed: edit.hostLabelProblem == nil`; `edit.problem == nil`; `Caught error: The host label can’t
  have a tab or another control character in it.` (`cc-fix1-red-i1-m3.txt`).
- GREEN, `--filter "PlanEditTests|SetupAdoptionTests"`: `Test run with 44 tests in 2 suites passed`
  (`cc-fix1-green-i1-m3.txt`).

### M-3: setup's default label
- Change: `SetupAdoption.thisMacNames` (`App/SetupAdoption.swift`) passes over a name holding an unsafe scalar, so
  the next name is used (or "Mac").
- Test: `SetupAdoptionTests.thisMacNamesPassOverANameWithAControlCharacter`. A computer name with a Tab falls back to
  the local host name; a C0 name and a U+2028 host name are both dropped; an emoji name is kept.
- RED: 2 expectation failures, same command and file as I-1. GREEN: same as I-1.

### M-4: what clusters
- Checked with a scratch Swift run: `"\r\n"` is 1 Character. `"\n\u{301}"`, `"\u{15}\u{200D}"`, `"\u{15}\u{FE0F}"`,
  `"\u{1B}\u{301}"`, `"\u{2028}\u{301}"` and `"\u{85}\u{301}"` are each 2 Characters (GB4/GB5). CR LF is the only
  cluster that hides a control scalar.
- Comments corrected in `PasteSafety.swift`, in `oneLine` (`ResticCommandText.swift`) and on
  `lineBreaksInsideGraphemeClustersAreFlattenedToo`.
- Test: `PasteSafetyTests.itLooksAtScalarsNotCharacters`, rewritten on CR LF: on its own, inside text, and in the
  shown form, where each of the two scalars is replaced.
- RED against a temporary Character-based `unsafeScalar` and `shown` (single-scalar Characters only), command
  `--filter PasteSafetyTests`: 4 issues, e.g. `PasteSafety.unsafeScalar(in: "\r\n") == "\r"` failed and
  `shown("a\r\nb")` did not give two U+FFFD (`cc-fix1-red-m4.txt`). The scalar check was then restored.
- GREEN, `--filter "PasteSafetyTests|lineBreaksInsideGraphemeClusters"`: `5 tests in 2 suites passed`
  (`cc-fix1-green-m4.txt`).

### M-2: variable names and a per-line catch-all in RestoreCommands
- Change: each variable name is checked ("the variable name “…”") and shown safely in the displayed texts. A final
  check runs on every line as it would be pasted, with secrets masked, for all three commands ("the line “…”").
- Test: `RestoreCommandsTests.aVariableNameWithAControlCharacterGivesASetupCommandThatCantBePasted` (name
  `X\u{15}touch y\n`), before and after the secrets are fetched.
- RED, `--filter aVariableNameWithAControlCharacter`: 6 issues (`pasteProblem` nil, displayed text unsafe)
  (`cc-fix1-red-m2.txt`).
- GREEN, `--filter "RestoreCommandsTests|RecoveryKitDocumentTests"`: 35 tests passed (`cc-fix1-green-m2.txt`).
- Mutation: with the name check removed, the catch-all alone gave "…the line “export X�touch y�=••••••••” has a
  character…" (`cc-fix1-m2-catchall-mutation.txt`).

### M-1: the kit's plain fields
- Change: `RecoveryKitDocument.make` gives the Address, Password, key, environment-value, Host label and Check-in URL
  fields a `pasteProblem` when their value holds an unsafe scalar: "Restorey doesn’t offer the repository password
  for copying: it has a character that a terminal would read as a keystroke if pasted. Type it by hand where it’s
  needed." Secrets are named by kind only. The existing view and model code turns Copy off and shows the sentence; the
  PDF prints it. Values are still shown and printed as stored. The restore commands' sentence now ends "Type it into
  Terminal by hand, without pasting any of it.", so nothing steers anyone to a field's Copy.
- Digest: `digest(for:)` is untouched, and the pinned test plus a digest check in the new test still pass.
- Tests: `RecoveryKitDocumentTests.aPlainFieldWithAControlCharacterIsNotCopied` (new) and
  `anAffectedCommandCarriesItsNoteAndAShownValue` (updated: Secret key and Host label now carry problems).
- RED, `--filter "RecoveryKitDocumentTests|RestoreCommandsTests"`: 19 issues (`cc-fix1-red-m1.txt`). GREEN: 36 tests
  passed (`cc-fix1-green-m1.txt`).

### README UTF-8 note
The "safe to paste" sentence now says it holds in a UTF-8 locale (Terminal's default).

### Fix-round concerns
- A kit field's value is printed raw in the PDF, as the ruling requires, so text selected and copied from the PDF can
  still carry the character. The printed sentence says not to paste it.
- Adopting a group whose existing snapshot host label holds a control character is still refused by the form. Setup's
  picker offers only repository hosts; M-3 covers only this Mac's own names.

Final `scripts/ci.sh` at `1f05122`: "==> All CI checks passed"; branch pushed.
