# Build records

What was decided while each plan was built, kept after the working folders were cleared (20 Nov 2026).
The code record is `git log`; the plans are in `docs/superpowers/plans/`.

- `2026-11-12-v0.1-ui/`: plan 2, the v0.1 UI (PR #2).
  - `progress.md`: the ledger. Every task, review round and `Ruling:` line.
  - `rulings-for-owner.md`: the rulings that needed the owner's decision.
  - `context.md`, `constraints.md`, `handoff.md`: the briefing every implementer got, and the restart handoff.
  - Diagnoses: `ci-runner-diagnosis*.md` (GitHub runner failures), `o1-diagnosis.md` (window activation),
    `dock-icon-diagnosis.md`.
  - Reviews: `final-review.md`, `final-rereview.md`, `final-review-parked.txt`, `polish-audit.md`, and the
    `arq-*-findings.md` comparisons with Arq.
- `2026-11-19-v0.1.1-controls/`: folder rules, pause lengths and Cancel Backup (PR #3).
  - `progress.md`: the ledger and rulings.
  - `global-constraints.md`: the rules every task followed.

Per-task briefs, reports, review diffs, CI logs and screenshots were working files and weren't kept.
- `2026-11-20-menu-bar-icon/`: the drive-and-badge menu bar icon. `progress.md`: the ledger, rulings and final review.
- `2026-11-20-v0.1.2-fixes/`: the v0.1.2 fixes (12 tasks: restic cache and error cap, held-back tidy, `/private` paths,
  wording, off-main link checks, icon follow-ups, the app's signature check, AppKit out of RestoreyCore, setup's
  atomic first backup, CI test log, the 30-minute hung-backup cap, new defaults for existing plans).
  - `progress.md`: the ledger, every `Ruling:`, the deferred minors and the final review.
  - `constraints.md`: the rules every task followed.
- `2026-11-21-upload-limit/`: the upload limit redesign (Mac-wide percentage of the measured upload, the window, the
  daily speed test). `progress.md`: the ledger, rebuilt from the session transcript (1 Dec 2026).
- `2026-11-23-visual-polish/`: the visual polish pass.
  - `rulings-and-deferred-minors.md`: every `Ruling:` and deferred minor from the ledger.
  - `live-check.md`: the owner's live look.
- `2026-11-27-backup-robustness/`: backup robustness, the marked-items restic patch, the folder-listings check and the
  test-suite fix (PR #5). `README.md` lists the parts; the two ledgers were rebuilt from the session transcript.
- `2026-12-01-v0.1-release/`: the v0.1 release pipeline (a tag makes a signed, notarised, stapled DMG on a draft release)
  and the three in-app items. The record of the pipeline's proof (`pipeline.md`) and of the first run of
  `docs/release-checklist.md` on the 0.1.0 DMG (`checklist-0.1.0.md`) are to come, once those runs have happened.
- `2026-12-10-waituntilexit-hang/`: the upload speed test's wait that never returned (CI run 48446197399).
  `reproduce.swift.txt`: the reproduction; `report.md`: the cause, the fix (`ProcessExit`) and what was verified.
