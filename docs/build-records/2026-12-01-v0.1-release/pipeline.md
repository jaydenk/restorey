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
