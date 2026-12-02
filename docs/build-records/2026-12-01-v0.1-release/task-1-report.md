# Task 1 report

Wrote docs/releasing.md (Steps 1 and 3). Commit b8e974f "Releasing: the one-off signing setup, cutting a release, dry runs, renewal".

Sections: intro and fixed-values table; One-off setup (a certificate, b App IDs, c profiles, d notary key, e GitHub environment and secrets table, f clean up); Cutting a release; A dry run; Running it at a desk; Renewing; If a key leaks.

Unsure / concerns:
- Apple and GitHub UI labels beyond the brief were avoided or described by goal (certificate type "G2 Sub-CA option", "Choose the Developer ID distribution type", "selected branches and tags option"). Owner may find slightly different wording.
- "Cutting a release" refers to docs/release-checklist.md and CHANGELOG.md, which don't exist yet (later tasks); the page links to the checklist.
- Added a few things not in the brief: `openssl rand -base64 24` for the password, `git push origin :refs/tags/vX.Y.Z` to delete a failed draft's tag, and that a profile alone can't sign. Also that the workflow refuses a tag not on `main` or not matching MARKETING_VERSION (design says the former; the latter via TAG_VERSION).
- The file was observed changed on disk after commit (system note); I made a post-write edit before committing only. Controller should confirm the committed content is what is wanted.

Self-review: every setup step can be followed from the page alone; secrets are never echoed or pasted into commands; Australian English used; no emoji; TODO.md not added.

## Fix note

Polish commit: .p12 password now goes to the clipboard via pbcopy, never the terminal; empty the Trash added to clean-up; three over-long lines re-wrapped; stray space before the full stop after "+" removed.
