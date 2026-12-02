# Review: control characters in pasted commands, and `:=` (653985c..cb1cc90)

Reviewer: scoped read-only review, 2 Dec 2026. Source read at cb1cc90 (not only the diff). No tests run beyond two
scratch probes (a Swift grapheme count, and bash 3.2 under `LANG=C`), both outside the repository.

**Spec verdict:** ✅ (items 1–7 met as written).
**Quality verdict:** changes required (one Important regression for existing plans; the rest Minor).

## A. Requirement compliance

| # | Item | Verdict | Evidence |
|---|------|---------|----------|
| 1 | Copy as restic Command refuses; names item; U+FFFD; nothing on pasteboard | ✅ | `ResticCommandText.swift:41-48` (refuseUnsafe before any rendering), `:82-108` (items by kind, then every argument and every rendered env name / shown value as `.option`), `:74-76` (catch-all over every rendered line); `ResticCommandRefusal` `:162+` stores only `PasteSafety.shown(value)`; `PlanRunner+CommandText.swift:25-45` maps to `AgentError.commandNotCopyable`; `PlanOverviewTab.swift:139-151` writes the pasteboard only on `.success`. |
| 2 | Restore Files / kit never refuse; `pasteProblem`; Copy disabled + sentence; kit prints sentence; digest unchanged | ✅ | `RestoreCommands.swift:68-107` (`make` never throws; address, each secret, host label checked); `RestoreFilesView.swift:44,50,53`; `RestoreFilesModel.swift:109-114` (guard before and after the secret fetch); `RecoveryKitView.swift:96-101`; `RecoveryKitModel.swift:102-104`; `RecoveryKitExport.swift:111-118`; `RecoveryKitDocument.swift:112-119`. `digest(for:)` is byte-identical to 653985c (diffed) and hashes plan facts only. |
| 3 | hostLabel / typed location / bucket folder refuse; chosen folders never refused | ✅ (as scoped) | `FormValidation.swift:112-123`; `StorageForm.swift:117-124` (check trims `.whitespaces`, the same set the save at `:188` trims, so the check is a superset of what is stored); `:140-143`; `.folder` kind and sources untouched (test `StorageFormTests` folder case). See finding I-1 for the side effect on stored labels. |
| 4 | `displayQuoted` quotes `:=` | ✅ | `ResticInvocation.swift:438-447`, by scalar pair; `displayQuotingQuotesAColonFollowedByEquals`; zsh/bash/sh/fish paste cases for `sftp:nas:=x`, `rclone:remote:=ls`. |
| 5 | Permanent harness control test | ✅ | `aControlCharacterInAQuotedFolderRunsACommandInBashAndSh` (bash, sh): asserts `leftInFolder == ["injected-h"]`. Harness pins `LANG=en_AU.UTF-8`, `TERM=dumb` (`ResticCommandTextTests.swift:~467`). |
| 6 | Scalar matching | ✅ | `PasteSafety.swift:14-27` uses `unicodeScalars`; `displayQuoted` scalar pairs; form checks run the scalar check after the Character `isNewline` check, and every newline scalar is also in the unsafe set, so nothing escapes. Attribution in `refuseUnsafe` uses `String ==` (canonical equivalence) but only for naming; the `.option` fallback and line check are scalar-based. |
| 7 | Australian English; no secret values logged | ✅ | Strings checked; secrets named by kind (`RestoreCommands.secretName`); refusal values come from arguments, env names, `RESTIC_PROGRESS_FPS`/excluded-attributes values and the masked address, never a Keychain value. |

## B. Completeness

Traced every pasteboard writer in `App/` (`grep NSPasteboard|ConcealedPasteboard.copy`):

- `PlanOverviewTab.copyCommand` — agent text only; agent refuses. **Closed.** The catch-all at `ResticCommandText.swift:74-76`
  means any scalar in any rendered line refuses, so this path is complete regardless of how the item list is built.
- `RestoreFilesModel.copy` — guarded twice (pre-fetch for address/label, post-fetch for secrets); view disables the
  button. **Closed for the values RestoreCommands checks.** There is no line-level catch-all here (finding M-2).
- `RecoveryKitModel.copy` — commands guarded; **plain fields (Address, Host label, Password, keys, env values) still
  copy raw** (finding M-1).
- Printed/PDF kit — affected commands printed in display form with the sentence; plain fields printed raw (selectable
  PDF text), by design.
- `StatusItemController` Copy Diagnostics, `HistoryList` copy, `PasswordView` secret copy — not commands; out of scope.

**Is Cc + U+2028/2029 sufficient?** For "a terminal's line editor reads it as a keystroke" in a UTF-8 locale, yes:
readline, ZLE and fish act on C0, DEL and (in some terminals) C1; Cc covers U+0080–U+009F including U+0085 NEL and
U+009B CSI. Cf (bidi overrides U+202A–202E/2066–2069, ZWSP/ZWJ, U+FEFF) are inserted as ordinary multibyte
characters by those editors; their risk is visual spoofing of what the window shows (Trojan-Source style), not
injection, and what is pasted stays quoted data. Excluding them is defensible and the tests pin that choice.

One class the chosen set does not cover, outside the agreed design: **in a non-UTF-8 locale (`LANG` unset/`C`),
bash 3.2's readline treats every byte ≥ 0x80 as a Meta keystroke.** Probe: piping `printf %s 'x\xc3\x8ay'` into
`env -i LANG=C /bin/bash --noprofile --norc -i` printed `x^Gy` and bytes `78 79` (the two bytes of U+00CA were consumed
as M-C and M-C-j); under `LANG=en_AU.UTF-8` the same input arrived intact. So any non-ASCII folder name is mangled (and
in principle can drive readline commands, e.g. M-C-j switches to vi mode) when pasted into bash/sh with no UTF-8
locale. Terminal.app and iTerm2 set a UTF-8 `LANG` by default and the harness pins one, so this is informational
(finding M-5), but the README's unconditional "safe to paste into … bash and sh" holds only in a UTF-8 locale.

## C. Test quality

- `ResticCommandTextTests` refusal tests discriminate: removing `refuseUnsafe` leaves the line catch-all, which
  throws `.option`, so every `expectRefusal(…, .folder/.exclusion/…)` fails on `item`; removing both makes
  `refusal()` return nil. `anythingElseWithAControlCharacterIsRefusedAsAnOption` exercises the fallback directly.
- `PasteSafetyTests.everyControlCharacterAndBothSeparatorsAreUnsafe` enumerates all 67 scalars and would catch a
  narrowed predicate; the "not refused" list pins the Cf decision.
- `itLooksAtScalarsNotCharacters` does **not** discriminate scalar vs Character matching: by UAX #29 GB4/GB5 a Cc
  scalar (and Zl/Zp) is always its own grapheme cluster except inside CR LF, and `"\n\u{301}"` is two Characters
  (confirmed: Swift prints `2`). The doc comment in `PasteSafety.swift:11` ("so is a line break with a combining mark
  after it") is therefore inaccurate (finding M-4). Harmless to behaviour.
- Digest pin (`theDigestIsUnchangedByPasteProblems`): the first expectation (`document.digest == digest(for: plan)`)
  is the meaningful one; the hex pin cannot prove "unchanged since 653985c" by itself because the function it calls
  is the same code, but I diffed `digest(for:)` against 653985c and it is identical, which is the real proof. As a
  forward regression pin it is worthwhile.
- `shReadsBackEveryByte`: the line-break-inside-quotes case is gone from this renderer because such a folder is now
  refused (and the test asserts that refusal); it gained `\`, `$` and a backtick, which exercise `shellQuoted`'s
  backslash rule and are better coverage of what can still be rendered. Byte-for-byte reading of control characters
  inside single quotes is still covered by the RestoreCommands `sh` tests on `revealedText`.
- App-target guards (`RestoreFilesModel.copy`, `RecoveryKitModel.copy`, view `.disabled`, export printing) have no
  automated tests; reviewed by reading only.

## D. Regressions

- Plans without control characters: Copy text, restore texts and the kit are unchanged (`revealedDisplayText`
  defaults to `revealedText`; `text` of commands 2/3 still equals `revealedText`; pinned strings unchanged per CI).
  `displayQuoted` now also quotes a `:=` value in run-log `displayCommand` (`ResticInvocation.swift:412`), cosmetic.
- Non-ASCII, emoji, combining marks, bidi marks: accepted everywhere (tests).
- Trailing Tab/newline in a typed label: trimmed and accepted; setup's adopt path now trims as Settings does.
- **Existing plans with a stored control character in the host label: regression (I-1).**

## Findings

### I-1 Important — an existing plan whose stored host label holds a control character can't be saved in Settings at all
`RestoreyCore/Sources/RestoreyCore/App/PlanEdit.swift:51,162,214` with `App/Settings/PlanPageParts.swift:79`.
`fields.hostLabel` starts as the stored label and `hostLabelProblem` is evaluated unconditionally inside `problem`,
which disables Save. Before this change a label such as `"a\tb"` was legal ("Anything on one line will do"); now
**any** edit to that plan (sources, schedule, retention, or rotating a leaked storage key) is blocked until the label is
changed, and changing it starts a new snapshot group and requires a new recovery kit. This contradicts the stated
intent in `FormValidation.swift:114-115` ("Labels stored before this rule are left as they are"). Failure scenario: a
user whose label contains a Tab needs to rotate a compromised B2 key, presses Save, and the button stays disabled
with "The host label can’t have a tab or another control character in it." Fix: apply the control-character rule
only when the label is changed (`changed(\.hostLabel)`), keeping the empty/one-line rules as they were.

### M-1 Minor — the kit's plain-field Copy buttons copy raw unsafe values, and the sentence steers people towards them
`App/RecoveryKit/RecoveryKitModel.swift:102-104`, `RecoveryKitDocument.swift:~84-108`. The affected command's
sentence says "Type it into Terminal yourself instead"; the natural next step is to copy the Address/Host label field
from the same kit and paste it after `export RESTIC_REPOSITORY=`. Failure scenario: a backup drive chosen through the
folder picker (never refused) has a volume name holding U+0015 plus a line break; the user copies the kit's Address
field into a terminal and the tail of the name runs as a command in bash/sh. Suggest disabling (or warning on) a
plain field's Copy when `PasteSafety.unsafeScalar(in: value) != nil`. Also, the advice is hard to act on: a control
character can't be typed from the printed kit (it prints invisibly in the field and as U+FFFD in the command).

### M-2 Minor — RestoreCommands has no catch-all; a raw plan's environment variable name is never checked
`RestoreCommands.swift:76-79` (`"export \(name)=…"`). Names are validated only by the app's form
(`StorageForm.environmentProblem`); the agent's `Plan.validationErrors` (`Config/Plan.swift:284-311`) does not check
them, so a hand-edited `config.json` (or any non-form client) can store a name holding a control scalar, and its
setup command gets no `pasteProblem` and an enabled Copy. Failure scenario: a name `X\u{15}touch y\n` from an
edited config yields a Copy-able "Tell restic where the repository is" whose paste runs `touch y` in bash. Copy as
restic Command does not have this gap because of its line check. Suggest the same final per-line check in `make`.

### M-3 Minor — a new plan's default host label (the Mac's names) is never validated
`App/Setup/SetupModel+Storage.swift:37`, `SetupAdoption.thisMacNames` (`SetupAdoption.swift:19-29`, trims only).
A created plan takes `ComputerName`/host name unvalidated; a ComputerName set with a control character (possible via
`scutil --set ComputerName`) is stored. Safety is still preserved (restore commands get a `pasteProblem`, Copy
refuses), but item 3's "stopped at the source" does not cover this path, and with I-1 that plan can't then be saved
in Settings. Failure scenario: Mac named with a Tab → new plan saved → every Settings save blocked.

### M-4 Minor — inaccurate grapheme claim in comments; one test doesn't discriminate what it says
`PasteSafety.swift:11` (and the same wording at `ResticCommandText.swift:~150` for `oneLine`): a line break followed
by a combining mark is two Characters (UAX #29 GB4), not one. `PasteSafetyTests.itLooksAtScalarsNotCharacters`
therefore passes under a Character-based implementation too. Failure scenario: a future maintainer trusts the comment
and "simplifies" to Character matching, believing this test guards it. Reword the comment; keep scalar matching.

### M-5 Minor (informational) — README's "safe to paste" claim is conditional on a UTF-8 locale
`README.md:250-261`. See B: under `LANG=C` bash 3.2 reads bytes ≥ 0x80 as Meta keystrokes. Failure scenario: a user
in a shell without `LANG` (e.g. SSH from a minimal terminal) pastes a command with `é` in a folder; the path arrives
mangled and the backup targets a wrong path. Suggest qualifying the claim ("in a UTF-8 terminal, as Terminal sets up
by default").

## E. The implementer's five concerns

1. **Refusal sentence logged (folder path with U+FFFD in agent.log)** — not a defect. Folder paths already appear in
   the logs (the diagnostic report says so), the value is scalar-sanitised, and no secret can be in it. Note the
   `.repositoryAddress` refusal logs the masked address; an rclone connection string with inline credentials is not
   masked (an existing open ticket), but such addresses are already in the plan settings the report includes, so
   this adds no new exposure class.
2. **Kit plain-field Copy copies raw values** — Minor (M-1); slightly more than cosmetic because the new sentence
   points people at exactly that workflow.
3. **Adopting a group whose snapshots use a control-character host label** — Minor. The form blocks the label, so
   the user must start a new group; restoring the old group is unaffected (restic directly, or the kit). Same as the
   existing newline behaviour. If I-1 is fixed by "only when changed", adoption is still a new value and still
   refused, which is consistent.
4. **zsh `ESC[201~` and Tab not reproduced in the harness** — not a defect. The refusal is a single predicate over all
   Cc scalars, unit-tested for both; the harness only needs to prove it can see the class, which the bash/sh control
   test does.
5. **Full-suite flakes under load** — not a defect of this change (unrelated tests, pass alone); worth a ticket since
   flaky CI erodes trust in the green line.

## Cannot verify from the diff / by reading

- App-level behaviour (disabled buttons, warning layout, PDF rendering of U+FFFD and of raw control characters in the
  plain fields) — App target, no tests, not run.
- That the pinned digest hex equals what 653985c produced — inferred from `digest(for:)` being byte-identical, not
  recomputed at the base.
- Terminal.app's own paste filtering of control characters (if any) — not probed; irrelevant to correctness of the
  refusal.
- Whether a stale (pre-fix) agent can answer `resticCommand` after an app update before it restarts; the app does no
  `PasteSafety` check of its own on `reply.text` (`PlanOverviewTab.swift:141-142`), so that window, if it exists,
  would bypass the refusal.

## Re-review of fix round 1 (cb1cc90..1f05122)

Read the fix diff and the implementer's "Fix round 1" report section; read `RestoreCommands.make` and `PlanEdit.saved`
at 1f05122 to confirm context. No tests run (CI green at 1f05122 per the implementer).

| Finding | Verdict | Evidence |
|---------|---------|----------|
| I-1 stored label blocks saving | **ADDRESSED** | `PlanEdit.hostLabelProblem` returns nil when the field equals `saved.hostLabel` as is or trimmed; `saved` is the stored plan (`PlanEdit.swift:60,68`). Test saves a key rotation for a plan stored with `mac\tmini`, keeps the label, still refuses a changed `mac\u{15}mini`, and keeps the empty-label rule. |
| M-1 kit plain fields copy raw values | **ADDRESSED** | `RecoveryKitDocument.make` gives Address, Password, keys, environment values, Host label and Check-in URL a `pasteProblem` via `copyProblem`; secrets are named by kind, address/label shown with U+FFFD. The existing generic view/model/export code disables Copy, shows the sentence and prints it. Values are still shown and printed as stored. `digest(for:)` untouched; the new test re-checks the digest. The command sentence no longer steers to field Copy ("Type it into Terminal by hand, without pasting any of it."). |
| M-2 RestoreCommands catch-all / variable names | **ADDRESSED** | Names checked by item ("the variable name “…”") and shown safely in `text` and `revealedDisplayText`; `caughtLine` checks every line as pasted with secrets masked (`plain`), for all three commands. Secrets stay checked by kind, so no secret value can reach a "the line …" sentence. The mutation run in the report shows the catch-all alone catches a bad name. |
| M-3 default label from Mac names | **ADDRESSED** | `SetupAdoption.thisMacNames` skips a name holding an unsafe scalar; test covers Tab, C0 and U+2028 fallbacks and keeps an emoji name. |
| M-4 grapheme comments / non-discriminating test | **ADDRESSED** | Comments in `PasteSafety.swift`, `oneLine` and the flattening test now say only CR LF shares a cluster (GB3; GB4/GB5 otherwise). The test now uses `"\r\n"` alone, inside text and in the shown form; the report shows it failing against a single-scalar-Character implementation. |
| M-5 README UTF-8 wording | **ADDRESSED** | README now says "safe to paste, in a UTF-8 locale (Terminal's default)". |

### New findings from the fix diff
None at Critical or Important. I found nothing the fix broke: pastes for plans without control characters are
unchanged (`caughtLine` only reads lines whose parts were already checked, so it adds no problem for safe values);
the copy guard now applies to any field with a `pasteProblem`, which is what was intended; field `description` and
mirror still don't include the sentence, and the sentence never holds a secret value.

### Out-of-scope observations
- A raw plan's environment variable name is still used unsanitised as the kit `Field.label` (and therefore its `id`,
  its accessibility label and its printed label) in the Environment variables section. This only matters for a
  hand-edited `config.json`; the copy is refused and the sentence uses the shown name, but the label itself would
  display or print the raw control character.
- The implementer's own note stands: PDF text selected and copied from a printed field still carries the raw
  character, as the ruling requires; the printed sentence warns against pasting it.

**Overall: approved.**
