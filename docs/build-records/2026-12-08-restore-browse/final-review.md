# Final review: restore-browse (54bbac7..0a4bc9e)

Read-only review in passes: crypto and agent first, then restic invocation and restore checks, then tree, browser, model and views. Nothing was built or run.

## Strengths

- `SnapshotIndex` is careful work. Each file gets its own key. Every chunk authenticates the header, the plan, its number and whether it is last. The writer and reader agree on where the last chunk falls, including a stream of exactly N MiB. Nothing decrypted is used before the whole file has authenticated.
- A restore of items can't turn into a restore of everything (`ResticInvocation.swift` `.restore`). If the full selection is missing, no snapshot is named and restic refuses.
- `indexSnapshot` now clears `indexRead` inside the read's own task, before the task ends. That fixes the spin soundly: no waiter can find a finished read still in the slot. The counter paths balance on every exit.
- Validation happens before any path is built. The snapshot ID is checked by `isValidID` at the top of `indexSnapshot`, and the plan ID is a `UUID`, so neither can climb out of `<caches>/listings/...`. The plan ID is also in the HKDF info and the authenticated data.

## Critical

None.

## Important

**I1. Untickable is judged by an entry's own name, never its folders'.** `BackupTree.swift:128-138`; the comment at `RestoreBrowser.swift:186-188` is wrong for this reason.
- The trigger is a file inside a folder whose name holds a control character (`bad\nfolder/x.txt`). The file's box shows, because its own name is clean, but its path contains `\n`, so `RestoreSelection(snapshotID:paths:)` returns nil.
- What the person sees: ticking that file, or unticking anything under a ticked folder above `bad\nfolder` (`untick` inserts siblings whose paths carry the `\n`), disables Restore with "That's too many separate items for one restore". It isn't true, and they can't tell what to untick.
- The tests cover only an untickable leaf.
- Fix: during `init`, compute a per-node "path tickable" bit (the parent's bit AND the node's own name check) and use it in `canTick`. Map an unexpected nil from `RestoreSelection` to its own sentence, not `.tooManyItems`.

**I2. Pause Backups and Cancel Backup reach the contents read.** `PlanRunner+Index.swift:237` puts the read's handle in `measurementHandles`, and `interrupt(planID:intent:)` and `cancel(planID:)` walk that list (`PlanRunner+Interrupts.swift:15,31`).
- Pausing a plan while Restore Files reads its backup kills the read; the window says the read was paused.
- With only a read running, Cancel Backup reports `.stoppedARun`.
- A read-ahead the setting started is lost this way and isn't put back in the queue.
- This contradicts "Not a run of the plan" (spec; header comment of PlanRunner+Index). Restores already avoid this by having their own slot.
- Fix: keep the read's handle in its own slot. Have `interruptAll` and `stopMeasurement`/`deletePlan` reach it, but not `interrupt(planID:)`.

## Minor

1. **Lines the scanner can't read are dropped silently.** `PlanRunner+Index.swift:323` (`IndexSink.consume`). The end-mark count only counts entries that were kept.
   - Effect: one node line `LsNode` fails to read puts every later entry at that depth under the wrong folder. The listing still opens as "whole".
   - With restic's regular output this is unlikely, but it breaks the integrity rule. Ticking a misplaced item reports it missing; it never fakes success.
   - Fix: a line with `"struct_type":"node"` that doesn't read sets `failed`.
2. **The Restore button's state is worked out on the main actor, on every render, across all ticks.** `RestoreBrowser.swift:183-185` builds every path before checking the limit. `canRestore` and `formProblem` each recompute it.
   - Tick home, then untick one file in a folder of 50,000 files: that makes about 50,000 roots, a walk and a string each, twice per render. `Ticks.state(of:)` is also O(roots) per visible row.
   - Fix: check `ticks.count > itemLimit` first, and cache the selection per change of ticks.
3. **The README says "Listings go when their backup is tidied away". The code only prunes when Restore Files fetches the list** (`PlanRunner+SnapshotList.swift:317-324`).
   - With the setting on and the window never opened, listings of forgotten backups pile up until the 2 GB limit (about 21 MB per backup).
   - Fix: prune after the backup's `forget`, or reword the README.
4. **Clear stops reads even when it then refuses.** `PlanRunner+Listings.swift:93` calls `stopAllIndexing()` (which also empties the read-ahead queue) before the busy check, so a Clear refused for a running backup still kills the window's read and drops queued read-aheads. Fix: stop indexing inside `runExclusively` after the check.
5. **Old searches aren't stopped.** The detached `BackupTree.search` runs to the end after its task is cancelled. Fix: pass a cancellation check into the loop every few thousand names.
6. **The contents load is keyed on the backup alone.** `RestoreFilesView` `.task(id: model.snapshots.selectedID)` leaves out `planID`. If a plan switch lands on the same default snapshot ID, `loadContents` never runs and the window shows "Reading…" for ever. Fix: use `id: (planID, selectedID)`.
7. **CHANGELOG overstates.** "The key never reaches the app" is true of the code paths. But `App.entitlements` shares the keychain access group, so the app *could* read the key. The README's caveat covers this; the CHANGELOG line doesn't.
8. **Allowlist comment.** `StatusPathPurityTests` says the meter runs on "the cache meter's own thread". It is its own actor on the shared pool. It is still off the runner's and state's actors, so the allowlist entry is sound and only the wording is off.
9. **The two deferred races:**
   - *A window request arriving as Clear runs:* Minor, accept. Either Clear refuses as busy (with a misleading "A backup is running") or the read fails at the rename and offers Try Again. No file is left half-written.
   - *A listing finished between a list of backups and its detached prune:* Minor, accept. It costs one re-read, and `loadIndex` already retries once.

## Review Focus results

1. **Odd names.**
   - Tab, newline, `$`, a trailing space and 255 bytes of non-ASCII survive the scanner, the writer (u16 length) and the parser.
   - Control characters can't be ticked, but see I1.
   - In patterns only `\ * ? [` are escaped, and every pattern starts with `/`, so `!` can't negate it.
2. **Missing items.** `RestoreFolder.missing` uses `lstat`, so a link counts as itself, and builds paths correctly for a shared folder of `/` and for names ending in a space. Any ending other than `restored` marks the folder "(incomplete)". Correct.
3. **Damaged index files.** A truncated, corrupt, wrong-version or `.partial` file never opens. A file that fails to open is deleted and read again. Correct.
4. **Concurrency.** There is one restic `ls` at a time, and a delete or drain is bounded. I found no lost wake-up or path that waits for ever. Pause reaches the read (I2).
5. **1.4 million entries.** Not measured; see "Declined to judge".

## Implementers' rulings

- **Task 2, untickable roll-up:** the rule is fine, but it rests on a wrong premise (I1): whether an entry can be ticked depends on its whole path, not its name.
- **Task 4, concern 2 (Clear):** acceptable as a race. The busy sentence it can produce is wrong (Minor 9).
- **Task 6b, per-file HKDF key:** agree; it is the right fix for random-nonce collisions.
- **Task 6b, not adding the key to the `Redactor`:** agree; the key is never given to restic and never logged.
- **Task 3, the missing check only after exit 0:** agree. Every non-zero exit already ends as not complete.
- **Every other ruling and decision:** agree.

## Declined to judge

- restic's `--include` matching of escaped patterns, `$`, trailing spaces and `<id>:/`: these depend on the vendored-restic acceptance tests, which I didn't run.
- Whether `restic ls --json` in 0.20 carries `struct_type`: the fixture says so; not checked against the binary.
- Keyboard handling (arrows, Space, Return in a `List`) and whether a click on the tick box also selects and opens the row: the view has never run.
- Search and open times at 1.4 million entries, and the ~21 MB XPC reply: not measured.
- Whether restic's `files_restored` counts folders, which matters for a restore of empty folders only.

## The encryption design as built

**Sound.**
- The 256-bit plan key comes from CryptoKit. It lives only in the data-protection keychain (not synchronizable, after first unlock). The app can't send it, a plan save refuses it, the helper never serves it, and deleting the plan removes it by prefix.
- Each file's key is HKDF-SHA256 (salt: 32 random bytes from `SecRandomCopyBytes`; info: a label plus the plan ID). So the nonce, 4 random bytes plus a 64-bit chunk counter, is unique under its key by construction.
- Each chunk authenticates the whole clear header, the plan, its number and a last-chunk flag. That defeats truncation at a chunk boundary, reordering, splicing between files, moving a file to another plan or backup, and appending.
- A chunk's plaintext is appended only after its tag verifies, and nothing is returned until every chunk has verified.
- Edge cases hold: a stream of exactly N MiB ends on a full chunk marked last; an empty stream would still seal one chunk; a file of only the header is refused.
- No path writes plaintext or the key to disk, logs, diagnostics or error text. The `.partial` file holds only ciphertext.
- The remaining exposure is the one the README states: anything that can read Restorey's Keychain items (the app included), and the names in the app's memory while the window is open.

## Assessment

**Ready to merge: with fixes.** Fix I1 and I2 first. I1 blocks restores with a false message. I2 makes Pause and Cancel reach work the spec says they don't. Neither exposes or loses files, and the encryption and the restore-everything safeguards are solid.
