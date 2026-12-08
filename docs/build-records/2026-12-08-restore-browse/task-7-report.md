# Task 7 report: documents and the full check

Commit: 0a4bc9e145475c3548add33f8ee57413554de51b "README, UI design note, changelog and release checklist: browsing a backup" (no trailers). Date checked with `date`: Tue 8 Dec 2026.

## What changed

- README.md
  - "Restore Files…" (under "The recovery kit"): rewritten for browsing. Covers the columns (opens at home), the tick states (mixed, roll-up), search (500 cap and its line), the reading line and the path field as the fallback (`/` = everything, Try Again), carrying ticks to another backup (the dropped sentence), names that can't be ticked (the exact row sentence), the restore of several items and how they are laid out (shared folder, "Restored 3 items …"), the 1,000-item limit and its advice (exact sentence), Return not pressing Restore while the columns show, and the check that each ticked item arrived ("Not in this backup", "(incomplete)").
  - Removed "Browsing a backup's files … aren't there yet". Also removed the stage 1 "One folder or file / Everything in this backup" description.
  - New paragraphs:
    - "The backup listings": what they are, where they live, mode, whole-or-absent, pruning (tidied away, plan deleted, 2 GB least recently opened first), one read at a time, never logged or in a diagnostic report.
    - Encryption: AES-256-GCM, 1 MiB chunks, HKDF-SHA256 per-file key from a per-plan 256-bit Keychain key, only the agent opens them, not in the recovery kit, and what it doesn't protect against.
    - "Keep new backups ready to browse": off by default, about a minute after each backup, only new backups, the count without a total.
  - Settings ▸ General bullet: the size includes the listings, plus the new switch. The Clear… paragraph: Clear removes the listings too and stops a read rather than refusing. Diagnostics "restic cache:" line: includes the listings.
- CHANGELOG.md `[Unreleased]`:
  - Added: browsing with ticks and search; several items in one restore, each checked; the setting.
  - Changed: what to restore is ticked, with the path field as the fallback; Clear also removes the listings, and the size includes them.
  - New Security section: the listings are encrypted.
  - Stage 1's (unreleased) Added entry no longer says "one folder or file … or everything".
- docs/superpowers/specs/2026-11-12-restorey-v0.1-ui-design.md: "(8 Dec 2026, browsing)" note at §5's Restore Files item; "(8 Dec 2026)" note at §6.1 for the cache row and the new switch, with its exact note text.
- docs/release-checklist.md step 4: wait for the contents, tick a folder in the columns, Restore to Downloads. Kept the three-file `diff` and the check that the third restic command names the same backup's ID.
- docs/superpowers/specs/2026-12-08-restore-browse-design.md: the status line says it was amended; dated "As built (8 Dec 2026)" notes added under the text they amend:
  - The app no longer works out the path or opens the file.
  - The count and end mark sit at the end; the version is inside the compressed stream.
  - The 2 GB limit; the prune never removes `.partial` after a list.
  - Encryption: a per-file HKDF-SHA256 key with 32 random header bytes, and why (key/nonce reuse at about 9,000 files). The 104-byte header with `RLSE`, version 2 and the nonce derivation; the authenticated data; the last-chunk rule; `unauthentic`; the Keychain account; the key is no credential; the "already read" check.
  - The single `loadIndex` request.
  - Setting-driven reads show a count without a total; "about" rounding.
  - Window request joins or hands back the setting's read; a closed window's waiting request starts no read.
  - Tick roll-up covering untickable names; `/` in the path field; search cap of 500; Return; Try Again; Control Pictures.
  - Limits of 1,000 items and 200,000 pattern bytes.
  - The missing-item check only after exit 0, the "Nothing at that path" case, and no fallback to everything.
  - Five names kept; the stage 1 dev build's last restore dropped.
- docs/superpowers/plans/2026-12-08-restore-browse.md: a dated note under Global Constraints saying the encryption section supersedes "never sent over XPC" and "the app opens that file directly".

## CI

Run 1 (started at 90acc8f before the documents, since nothing it checks reads them), all passed:

```
Test run with 1685 tests in 119 suites passed after 27.406 seconds with 1 known issue.
Test run with 581 tests in 39 suites passed after 488.782 seconds.
Test run with 2 tests in 1 suite passed after 0.213 seconds.
Test run with 7 tests in 3 suites passed after 0.271 seconds.
==> All CI checks passed
```

Run 2 (after the commit, at 0a4bc9e), exit 0:

```
Test run with 1685 tests in 119 suites passed after 25.590 seconds with 1 known issue.
Test run with 581 tests in 39 suites passed after 445.285 seconds.
Test run with 2 tests in 1 suite passed after 0.226 seconds.
Test run with 7 tests in 3 suites passed after 0.182 seconds.
==> All CI checks passed
```

No flaky test failed in either run. No code fix was needed.

## Statements in the documents I couldn't confirm by running the app

- Keyboard: the arrow keys move through the columns, Space ticks and Return opens a folder; in search results Return or a double-click reveals the item. The code implements all of this, but Task 6 never saw it running (README, Restore Files bullets).
- "Return doesn't press Restore to Downloads while the columns show" comes from Task 6's report and the code's key-equivalent handling, not from use.
- "Choose…" in the path field: the button still exists in `pathField`, so the README and changelog keep it.
- The setting's cost of "about a minute after each backup of a home folder" is the design's measurement (46–61 s on B2). Nobody has timed it in the built app.
- §6.1: "dimmed until the background process has answered, and a save it refuses puts the switch back with the reason" comes from Task 5's report about GeneralPane. I didn't read GeneralPane.swift myself.

## Concerns

- The changelog's stage 1 Added entry (unreleased) was reworded so it no longer describes the removed choice. That edits an existing Unreleased entry, which is reasonable since stage 1 never shipped.
