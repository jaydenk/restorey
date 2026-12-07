# v0.1 release: build record (1–2 Dec 2026)

Plan 3 of v0.1: the release pipeline and three in-app items (Copy as restic Command, Create Diagnostic Report, Clear
restic’s cache). Design: `docs/superpowers/specs/2026-12-01-v0.1-release-design.md`; plan:
`docs/superpowers/plans/2026-12-01-v0.1-release.md`. Pull request 6 (the pipeline) merged 2 Dec 2026.

- [ledger.md](ledger.md): the controller's ledger: the pre-flight scan, every ruling made during the work, each task's
  review outcome, deferred and parked findings, and the dry run's acceptance checks. Copied from the git-ignored plan
  workspace so it outlives it.
- `task-1-report.md` … `task-8-report.md`: each task's implementer report, with test and fix-round evidence.
- [final-fix-wave-report.md](final-fix-wave-report.md): the fixes after the whole-branch review, including the shell
  quoting work (notes as no-op lines; backslashes for fish; escaping by Unicode scalar).
- [control-characters-fix-report.md](control-characters-fix-report.md) and
  [control-characters-fix-review.md](control-characters-fix-review.md): the fix for control characters in commands
  meant for pasting, its review, and the one fix round that followed.
- [pipeline.md](pipeline.md): the dry runs of the release workflow and the v0.1.0 tag run, with each one's signing
  report beside it.
- `checklist-0.1.0.md`: the release checklist's first run on the draft's DMG: steps 1 to 4 passed on 7 Dec 2026, step 4 with the departures it lists; published as a pre-release that day.

## Open when this record was written

- A control character in a folder name, exclusion or host label is read as a keystroke when a copied command is pasted
  into an interactive shell (found by the last review; the owner to decide whether it is fixed before the tag).
- Tickets due 16 Dec 2026: zsh expands `:=` in a bare `export` value; rclone connection strings with embedded
  credentials aren't masked; the log redactor's fallback path matches by Character.
- 2 Dec 2026: fixed before the tag, on the owner's instruction: the control-character item above (Copy as restic
  Command refuses such a command, naming the item; Restore Files and the recovery kit say a command can't be pasted
  instead of offering it; new host labels, typed locations and bucket folders refuse control characters: `ba5ed1a`,
  `505c991`, `d09fc30`) and the `:=` ticket (`0e18220`). The other two tickets stay open.
- 2 Dec 2026, fix round 1 on that work: a stored host label with a control character no longer blocks saving
  (`71f4cc1`, with setup's default label passing over such a Mac name); restore commands check variable names and
  every line (`1089680`); the kit's plain fields holding one aren't copied (`246846c`); PasteSafety's comments and test
  corrected (`b810cfa`).
- 3 Dec 2026: `v0.1.0` tagged on `830ded0`; the tag run made the draft pre-release with the DMG and its checksum. The
  release checklist and publishing are the owner's and still to do.
