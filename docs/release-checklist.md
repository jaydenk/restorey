# Release checklist

This is what the owner does with a release's DMG before anyone else can download it. [Releasing](releasing.md) makes the
DMG as a draft on GitHub; this checklist runs on that exact file, on the owner's Mac beside the development build
(`RestoreyDev`), including a real restore. Copy it into `checklist-<version>.md` in the build record of the plan that
made the release, `docs/build-records/<date>-<plan>/` (named as [the other folders there](build-records/README.md)
are: the date the plan started, then its short name), as the run starts, and record what each step showed there. For
0.1.0 that is `docs/build-records/2026-12-01-v0.1-release/checklist-0.1.0.md`. The result is then kept with the
release.

The release app is `Restorey.app`, bundle ID `com.jaydenkerr.restorey`, with its logs in `~/Library/Logs/Restorey`
(`agent.log` and `app.log`). It is separate from the development build, which keeps its logs in
`~/Library/Logs/Restorey-Dev`, so the two sit side by side. The release app doesn't see the development build's plans:
it carries on with an existing repository through setup: the repository's location at "Where backups go" and Check,
then its password and "Open Repository" and "Use This Repository" on the password step.

The DMG is for Apple silicon Macs running macOS 27 or later (`project.yml` sets the deployment target to 27.0).

- [ ] **1. The download matches.** Download `Restorey-<version>.dmg` and `Restorey-<version>.dmg.sha256` from the draft
  release into one folder, then run this in that folder:

  ```sh
  shasum -a 256 -c Restorey-<version>.dmg.sha256
  ```

  It must print `Restorey-<version>.dmg: OK`.

- [ ] **2. It installs and opens as an ordinary download.** Download the DMG in Safari or another browser for this
  step (a download with `gh` or `curl` carries no quarantine flag, so Gatekeeper's first-open path wouldn't be
  exercised), open it, drag Restorey to Applications in Finder
  (the DMG holds `Restorey.app` and a link to `/Applications`), eject the DMG and open Restorey from Applications.
  Check:
  - macOS shows only its ordinary first-open prompt for a downloaded app, with no warning that the app is damaged or
    from an unidentified developer.
  - The quarantine flag is present, which is normal after a download. If `xattr -p` prints "No such xattr", the file
    wasn't an ordinary browser download and this step hasn't tested Gatekeeper's first-open path: download it again
    in a browser.

    ```sh
    xattr -p com.apple.quarantine /Applications/Restorey.app
    ```

  - The app is not translocated. Setup would offer "Move Restorey to Applications" instead of going on if it were
    (the app refuses a copy that isn't inside `/Applications` or that runs from an `AppTranslocation` folder). To see it
    for yourself, `ps -ax -o command | grep '[R]estorey.app'` must show a path under `/Applications/Restorey.app/` and
    none under `/private/var/folders/`, and `~/Library/Logs/Restorey/app.log` contains, from the minutes you opened the
    app, a line like `App 0.1.0 (<build>) started at /Applications/Restorey.app`.
  - The agent registers: `~/Library/Logs/Restorey/agent.log` has an `Agent started` line from the minutes you opened
    the app, in the form `Agent started, label <label>, pid <pid>`.

- [ ] **3. Setup works end to end.** Go through setup (README, "Using Restorey"): Full Disk Access, then give it the
  existing repository's location at "Where backups go" and press Check, enter its password and press "Open Repository"
  and then "Use This Repository" on the password step (the release app has no plans of its own), save the recovery kit
  somewhere other than this Mac, then start one backup. The backup must finish with success: the plan's Overview says so
  and its latest run in History is a success, with a log that opens.

- [ ] **4. A real restore.** Open the menu's "Restore Files…". In "Backup to restore", choose the backup step 3 made
  (its row says "this plan"). Wait for its contents to show in the columns under "What to restore" (the first time,
  "Reading this backup’s contents…" for about a minute for a home folder), go to a folder in them, tick its box (the
  line beside the search field then counts it), and press Restore to Downloads. When it says "Restored … to
  Downloads", press Show in Finder. Pick three files from the restored folder whose size and modification time haven't
  changed on this Mac since the snapshot, and compare each with its original:

  ```sh
  diff -r ~/Downloads/"Restored <name> <date>"/<name>/<file> /<path of the folder>/<file>
  ```

  Each `diff` must print nothing. If no three files qualify, say so in the record rather than passing it. Then
  right-click that backup in the list, choose Show restic Commands…, and check the third command names the same
  backup's ID. Delete the restored folder afterwards.

- [ ] **5. An update keeps working (from the second release on; not applicable to 0.1.0).** With the previous release
  installed, quit Restorey from its menu (Finder won't replace an app that is running; the agent keeps running, which
  is what this step tests), drag the new DMG's `Restorey.app` over it in Finder (Replace), then open it. Check:
  - `~/Library/Logs/Restorey/agent.log` has the line below (the old agent noticing that its files were replaced),
    followed by a new `Agent started` line from the new build:

    ```
    This agent's executable was replaced by an update: finishing the restic step in progress, then exiting so launchd starts the new one
    ```

  - `~/Library/Logs/Restorey/app.log` has the app's side of the version handshake. When the app is the one that
    restarts the agent, it logs `Asking the agent to finish any run in progress and exit`, then
    `The agent has finished; waiting for launchd to start it again`, and ends with
    `The agent restarted and now runs <version> (<build>)`, naming the new version. When the agent restarts itself
    first (the update was dragged in while the app wasn't running), the `agent.log` lines above are the evidence.
  - Full Disk Access is still on, no Keychain prompt appears, and the menu shows the plan's status as before.

- [ ] **6. Publish, or don't.** If every step above passed, publish the draft (the workflow already marks it a
  pre-release) and note the date. If it won't be published, say why in the record.

## When a step fails

Don't publish. Delete the draft and its tag, fix the problem on a branch, merge it and tag again:

```sh
gh release delete vX.Y.Z --yes
git push origin :refs/tags/vX.Y.Z
```

Delete the local tag too (`git tag -d vX.Y.Z`) so it can't be pushed again by mistake. Record the failed run in the
checklist's record, then follow "Cutting a release" in [Releasing](releasing.md) from the start and run the checklist
again on the new draft.
