# The release pipeline's dry runs

## Dry run 1: the first execution of the workflow (2 Dec 2026)

- Run: https://github.com/jaydenk/restorey/actions/runs/46805798545, started by hand from `main` at d4c7a6e (the merge
  of pull request 6), 03:52:54Z to 04:19:53Z: 27 minutes. Success on the first execution; no fallback was needed.
- It predates the three in-app items and the final-review fixes. The dry run that counts for v0.1.0 is the one on
  `main` after the in-app items branch merges; its result goes below.

| Check | Result |
|---|---|
| The credentials check lists a valid Developer ID Application identity for X72LEXP4DY | Passed (the runner has Apple's intermediate certificate) |
| Both profiles install by name; the notary credentials work in the check and the install | Passed |
| The check step deletes its keychain and the four profile copies | Passed |
| `scripts/ci.sh` passes with no signing material present; the working tree is clean before the release | Passed ("Working tree clean at d4c7a6e") |
| The archive and export finish with the key imported non-extractable and for `codesign` only | Passed (`-x -T /usr/bin/codesign` stays) |
| Both notary verdicts are Accepted | Passed (the app, then the DMG) |
| The signing report has exactly two `source=Notarized Developer ID` lines, then the staple validation and `syspolicy_check: no findings` | Passed ([the report](dry-run-1-signing-report.txt)) |
| The signing material is removed straight after `release.sh`; the backstop finds nothing | Passed |
| The `release-logs` artefact holds logs, the two notary replies, the checksum and the signing report, and no DMG | Passed |
| No release is created | Passed ("Create the draft release" skipped) |
| The build number equals the commit count (349) | Passed |
| No e-mail address or password text in the run log or the artefact | Passed |
| Gatekeeper assessments are enabled on the runner | Passed (no `override=security disabled`) |

## Dry run 2: the one that counts for v0.1.0 (3 Dec 2026)

- Run: https://github.com/jaydenk/restorey/actions/runs/46976145089, started by hand from `main` at abfacc6 (the merge
  of pull request 7, with the three in-app items and the control-character fix). Success.
- It is the first run under the `release` environment's required reviewer: it waited for the owner's approval before
  any step ran, so its elapsed time (21:36:28Z on 2 Dec to 00:16:42Z on 3 Dec) is mostly that wait.

| Check | Result |
|---|---|
| The run waits for the required reviewer before the job starts | Passed (status `waiting` until the owner approved) |
| The credentials check lists a valid Developer ID Application identity for X72LEXP4DY | Passed |
| Both profiles install by name; the notary credentials work in the check and the install | Passed |
| The check step deletes its keychain and the four profile copies | Passed |
| `scripts/ci.sh` passes with no signing material present; the working tree is clean before the release | Passed ("Working tree clean at abfacc6…") |
| The archive and export finish with the key imported non-extractable and for `codesign` only | Passed |
| Both notary verdicts are Accepted | Passed (the app, then the DMG) |
| The signing report has exactly two `source=Notarized Developer ID` lines, then the staple validation and `syspolicy_check: no findings` | Passed ([the report](dry-run-2-signing-report.txt)) |
| The signing material is removed straight after `release.sh`; the backstop finds nothing | Passed |
| The `release-logs` artefact holds logs, the two notary replies, the checksum and the signing report, and no DMG | Passed |
| No release is created | Passed ("Create the draft release" skipped; no release exists) |
| The build number equals the commit count (385) | Passed |
| No e-mail address or password text in the run log or the artefact | Passed (the two password secrets appear only as `***`) |
| Gatekeeper assessments are enabled on the runner | Passed (no `override=security disabled`) |

Not proven by a dry run: the tag-format and ancestry check on a real tag, the tag matching the project's version, a
dated changelog heading, `gh release create --draft --verify-tag`, and the draft's assets being invisible when signed
out. The first tag is their first run.

## The v0.1.0 tag run (3 Dec 2026)

- Run: https://github.com/jaydenk/restorey/actions/runs/47010182886, started by pushing the tag `v0.1.0` on 830ded0
  (the merge of pull request 8, which dated the changelog). Success, every step.
- It waited for the owner's approval, as dry run 2 did. The steps a dry run can't prove ran here for the first time.

| Check | Result |
|---|---|
| The tag's format and its place on `main` are checked | Passed ("Release 0.1.0 from 830ded0…, on main") |
| The tag matches the project's version and the changelog heading is dated | Passed (`release.sh` ran to the end; the heading reads `## [0.1.0] - 2026-12-03`) |
| Both notary verdicts are Accepted | Passed (the app, then the DMG) |
| The signing report has exactly two `source=Notarized Developer ID` lines, then the staple validation and `syspolicy_check: no findings` | Passed ([the report](v0.1.0-signing-report.txt)) |
| The build number equals the commit count (388) | Passed |
| `gh release create --draft --prerelease --verify-tag` makes the release | Passed: "Restorey 0.1.0", a draft and a pre-release, on `v0.1.0` |
| The draft holds the DMG and its checksum, and nothing else | Passed (`Restorey-0.1.0.dmg`, 21,521,132 bytes; `Restorey-0.1.0.dmg.sha256`) |
| The draft's DMG, downloaded to another Mac, matches its checksum, validates its staple and passes Gatekeeper | Passed (`shasum -c` OK; "The validate action worked!"; `accepted`, `source=Notarized Developer ID`, team X72LEXP4DY) |
| The draft is invisible when signed out | Passed (the release's API address answers 404 and the releases list is empty without a token) |
| The signing material is removed; the artefact holds no DMG | Passed |
| No e-mail address in the run log or the artefact; Gatekeeper assessments enabled on the runner | Passed |

SHA-256 of the DMG: `d26fc8b76d0b81925bf48f7c995801cb675834c850ba87e34f15fd0640bb5d69`.

Still to do, both the owner's: the release checklist on the draft's DMG (`checklist-0.1.0.md`), then publishing.
