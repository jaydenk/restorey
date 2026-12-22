# In-app updates with Sparkle: design

22 Dec 2026. **Status: approved by the owner on 22 Dec 2026.** The hand test's first four parts passed on a
spare Mac the same day ([results](../../build-records/2026-12-22-in-app-updates/sparkle-hand-test.md)), with five
corrections to this document listed there. The owner asked for Sparkle and put it
in 0.3.0 on 22 Dec 2026 ([roadmap](../../roadmap-0.3.0.md), item 9); the product design had it in v1.0 (§13). The
owner's decisions are at the end.

## Why

Updating today means downloading a DMG, quitting Restorey, because Finder won't replace a running app, then dragging
the new copy over the old one. Nothing tells anyone that a new version exists. The owner asked whether Sparkle can do
this.

It can. Restorey already has the hard half: the agent notices that its executable was replaced and restarts itself,
because a hand-dragged update does the same thing to it.

## Goal and non-goals

- **Goal:** Restorey says when a newer published release exists, and installs it on request without a trip to Finder.
- **Goal:** only a release the owner has published after the checklist is ever offered.
- **Goal:** an update started in Restorey waits for a running backup or restore to finish.
- **Not a goal:** installing silently, delta updates, beta channels, a Homebrew cask, or updating the agent apart from
  the app.
- **Must not:** put the private signing key where a log, an artefact, a pull request or an assistant can see it.
- **Must not:** send anything about the Mac beyond what a file download sends.

## Research findings

Checked on 22 Dec 2026 against Sparkle's documentation, its source at tag 2.11.0, GitHub's documentation and our code.
**Documented** means a primary source says it, **Observed** means it was read in our code or measured, and **Inferred**
means it follows from those but hasn't been tried.

### Sparkle itself

- The current stable version is 2.11.0, published 13 Dec 2026. It needs macOS 12 or later and is MIT licensed, with
  bundled third-party notices. **Documented:** [release](https://github.com/sparkle-project/Sparkle/releases/tag/2.11.0),
  [Package.swift](https://github.com/sparkle-project/Sparkle/blob/2.11.0/Package.swift),
  [LICENSE](https://github.com/sparkle-project/Sparkle/blob/2.11.0/LICENSE).
- It is actively maintained, and its own guide covers notarised Developer ID apps shipped as a DMG. It is the sensible
  choice for this app. **Inferred** from the release history and [the guide](https://sparkle-project.org/documentation/).
- Several releases this year fixed security problems. Two advisories rated high were fixed in 2.9.6 and one in 2.11.0. Using it means keeping it up to date. **Documented:**
  [advisories](https://github.com/sparkle-project/Sparkle/security/advisories).
- Swift Package Manager gets a prebuilt framework whose checksum is in `Package.swift`. **Documented:** as above.
  XcodeGen takes it as a remote package. **Documented:**
  [project spec](https://github.com/yonaskolb/XcodeGen/blob/master/Docs/ProjectSpec.md#swift-package).
- `SPUUpdater`, `SPUStandardUpdaterController` and `SPUUpdaterDelegate` are marked main-actor, and `SUAppcastItem` is
  sendable, which suits our strict concurrency. `SPUStandardUserDriverDelegate` has no such mark, so conforming to it
  may need an isolated conformance. **Documented:**
  [headers](https://github.com/sparkle-project/Sparkle/tree/2.11.0/Sparkle); the last part is **Inferred**.

### An app that isn't sandboxed

- Restorey isn't sandboxed: its only entitlement is the Keychain group. **Observed:** `App/App.entitlements:5`.
- It doesn't need Sparkle's XPC services, and must not switch them on. They can be removed, with a documented script.
  **Documented:** [sandboxing guide](https://sparkle-project.org/documentation/sandboxing/#removing-xpc-services).
- Sparkle ships its helpers (`Autoupdate`, `Updater.app`) ad-hoc signed with the hardened runtime. Xcode's archive and
  export re-sign them, which is the route `release.sh` takes. By hand, the order is XPC services, `Autoupdate`,
  `Updater.app`, then the framework, without `--deep`. **Documented:**
  [code signing](https://sparkle-project.org/documentation/sandboxing/#code-signing). The ad-hoc signatures were
  **Observed** in the 2.11.0 download.
- `scripts/verify-release-signing.sh:58` checks the app, the agent and restic by name. It wouldn't check Sparkle's
  helpers one by one. **Observed.**
- macOS lets an app be updated by code from the same team, and blocks other teams unless the app allows them.
  **Documented:** [WWDC22, What's new in privacy](https://developer.apple.com/videos/play/wwdc2022/10096/). Sparkle's
  installer checks that its own team matches and only then swaps the apps atomically. **Documented:**
  [SUPlainInstaller.m, lines 349–366](https://github.com/sparkle-project/Sparkle/blob/2.11.0/Autoupdate/SUPlainInstaller.m#L349-L366).
  So the helpers must carry our signature.

### Signing keys

- `generate_keys` makes an EdDSA key, keeps the private half in the login keychain and prints the public half, which
  goes in `SUPublicEDKey`. `-x <file>` exports the private key and `-f <file>` imports it. **Documented:**
  [EdDSA signatures](https://sparkle-project.org/documentation/#eddsa-ed25519-signatures).
- In CI, `generate_appcast` and `sign_update` read the key from standard input with `--ed-key-file -`. Passing it as an
  argument (`-s`) is deprecated as insecure. **Documented:**
  [security changes, 2.2.2](https://sparkle-project.org/documentation/security-and-reliability/).
- The appcast always carries a signature of the DMG. With `SURequireSignedFeed` the feed itself, and any separate
  release notes file, is signed too. That needs `SUVerifyUpdateBeforeExtraction`. **Documented:**
  [signing feeds](https://sparkle-project.org/documentation/#signing-feeds).
- If the public key in the app doesn't match the private key, `generate_appcast` only prints a warning and leaves out
  the signature. The workflow must check for itself. **Documented:**
  [Appcast.swift, lines 198–211](https://github.com/sparkle-project/Sparkle/blob/2.11.0/generate_appcast/Appcast.swift#L198-L211).
- **A lost key is recoverable.** An update can change either the EdDSA key or the Developer ID certificate, not both at
  once. With verification before extraction, that needs a notarised, stapled, Developer ID signed DMG, which ours is.
  With signed feeds, copies in use refuse the new feed for 20 days (`SUSignedFeedFailureExpirationInterval`), then
  accept it without release notes. **Documented:**
  [rotating keys](https://sparkle-project.org/documentation/#rotating-signing-keys),
  [security settings](https://sparkle-project.org/documentation/customization/#security-settings).

### The archive

- Sparkle installs from a DMG, and says the file used for the website can be reused. It recommends APFS with lzfse for
  speed. **Documented:** [distributing](https://sparkle-project.org/documentation/#4-distributing-your-app),
  [archiving](https://sparkle-project.org/documentation/publishing/#archive-your-app). It skips symbolic links, so the
  Applications link in our DMG is ignored. **Documented:**
  [SUDiskImageUnarchiver.m, lines 221–225](https://github.com/sparkle-project/Sparkle/blob/2.11.0/Autoupdate/SUDiskImageUnarchiver.m#L221-L225).
- Updates are compared by `CFBundleVersion`, which must rise. Ours is the commit count. **Observed:** `scripts/release.sh`,
  `build_number=$(git rev-list --count HEAD)`.
- The 0.2.0 DMG is 22.2 MB (**Observed**). Delta updates would save little, and need every older DMG at release time.
  Several of this year's advisories were in the delta code. Not worth it (**Inferred**).

### Hosting on GitHub

- `releases/latest/download/<asset>` links to an asset of the latest release. **Documented:**
  [linking to releases](https://docs.github.com/en/repositories/releasing-projects-on-github/linking-to-releases).
- The latest release is "the most recent non-prerelease, non-draft release". **Documented:**
  [REST, releases](https://docs.github.com/en/rest/releases/releases#get-the-latest-release). It holds for us today: 0.1.0 is
  a published pre-release and 0.2.0 a draft, and `releases/latest/download/appcast.xml` gives 404 (**Observed**, though
  no release has that asset yet), as does the API's latest release.
- A draft's DMG gives 404 to someone signed out; 0.1.0's redirects to its file. **Observed.**
- A workflow on `release: published` does run when a draft is published, pre-releases included. **Documented:**
  [release event](https://docs.github.com/en/actions/reference/workflows-and-actions/events-that-trigger-workflows#release).
- `raw.githubusercontent.com` serves files with a 5-minute cache. **Observed.**

### Replacing a running app, and the agent

- Sparkle asks the app to quit with an ordinary quit event, which the app may delay or refuse, waits for it to exit,
  swaps the bundle and opens the new copy. **Documented:**
  [InstallerProgressAppController.m](https://github.com/sparkle-project/Sparkle/blob/2.11.0/Sparkle/InstallerProgress/InstallerProgressAppController.m).
- It finds what to quit by bundle ID **and** bundle path. Our agent has a different ID and path, so Sparkle neither
  waits for it nor stops it (**Inferred** from the same file). Sparkle's maintainer says an app must look after its own
  agent, in a way that also works for updates made without Sparkle. **Documented:**
  [discussion 2423](https://github.com/sparkle-project/Sparkle/discussions/2423),
  [discussion 2572](https://github.com/sparkle-project/Sparkle/discussions/2572).
- Restorey does that already. **Observed:**
  - the agent checks its executable every 5 seconds (`RestoreyCore/Sources/AgentCore/ReplacementWatch.swift:10`);
  - once replaced, it finishes the restic step in flight, starts no other and exits
    (`RestoreyCore/Sources/AgentCore/AgentState+Lifecycle.swift:173`), and launchd's `KeepAlive` starts the new one;
  - the new app waits for a replaced agent and never repairs it automatically (`App/AgentSupervisor.swift:216`).
- **Replacing the app in the middle of a step still has a cost:**
  - `forget`, `prune` and `check` wait for the next backup (`PlanRunner+Backup.swift:211`);
  - the new app can't talk to the old agent, so the menu shows no progress, and warns after 30 minutes
    (`README.md:392`);
  - **a backup to S3 or B2 that runs for more than 12 hours after getting its keys can fail.** restic then runs the
    helper again for fresh ones (`HelperProtocol.swift:32`). That is the new helper, which the old agent refuses.
    **Inferred**, and it applies to a hand-dragged update today.
- `updater(_:shouldPostponeRelaunchForUpdate:untilInvokingBlock:)` lets the app hold the install and continue it later.
  It is asked once per update. **Documented:**
  [SPUInstallerDriver.m, lines 521–535](https://github.com/sparkle-project/Sparkle/blob/2.11.0/Sparkle/SPUInstallerDriver.m#L521-L535).
- During the hold, Sparkle's "Ready to Install" window stays open. It can be minimised but not closed, and its button
  does nothing more. If the app quits, the update installs and the app isn't reopened. **Inferred** from
  [SPUStandardUserDriver.m](https://github.com/sparkle-project/Sparkle/blob/2.11.0/Sparkle/SPUStandardUserDriver.m) and
  [AppInstaller.m](https://github.com/sparkle-project/Sparkle/blob/2.11.0/Autoupdate/AppInstaller.m).
- **Full Disk Access** follows the designated requirement, which for Developer ID names the bundle ID and the team
  (`docs/spike-findings.md:328`). It survived in-place replacement in the spike (`docs/spike-findings.md:93`).
  **Observed** for hand replacement, **Inferred** for Sparkle.
- **Keychain items** are in the data protection keychain, reached through the team's access group
  (`KeychainSecretStore.swift:28`). Neither changes with an update. **Observed.**

### A menu bar app

- Restorey is `LSUIElement` (`App/Info.plist:29`), and an ordinary app while one of its windows is open
  (`App/WindowActivation.swift:97`). **Observed.**
- For an app with no Dock icon, Sparkle puts a scheduled alert behind other windows, except just after launch, so it is
  easily missed. Its answer is the "gentle reminders" API, where the app shows its own quiet notice. **Documented:**
  [gentle reminders](https://sparkle-project.org/documentation/gentle-reminders/).
- Sparkle checks only while the app runs. It is in the app, not the agent. Open at login is on by default
  (`App/LoginItem.swift:4`), so for most people that is always.

### Privacy

- System profiling is off by default. **Documented:**
  [customisation](https://sparkle-project.org/documentation/customization/). The request then carries only a user agent
  with the app's name and version and Sparkle's version. **Documented:**
  [SPUUserAgent+Private.m](https://github.com/sparkle-project/Sparkle/blob/2.11.0/Sparkle/SPUUserAgent%2BPrivate.m).
- GitHub, and the storage host it redirects to, see that and the Mac's IP address. The owner's servers are not
  involved. **Inferred.**

### Other ways to do it

- **Tell people and open the download page.** Small, and needs no key. It leaves the quit-and-drag step the owner
  complained about.
- **Homebrew cask.** Useful as well, but only for people who use Homebrew, and the app still wouldn't say anything.
- **Mac App Store.** Its rules require sandboxing and ban processes that keep running after the app quits without
  consent. **Documented:** [guideline 2.4.5](https://developer.apple.com/app-store/review/guidelines/#software-requirements).
  A backup tool that needs Full Disk Access and runs restic from an agent is a poor fit (**Inferred**).

## Approaches

All three use Sparkle's standard windows. They differ in where the appcast lives.

1. **The appcast is an asset of each release (recommended).** The Release workflow makes and signs `appcast.xml`
   beside the DMG and attaches both to the draft. The app reads `releases/latest/download/appcast.xml`. Publishing the
   draft is the only switch: the DMG and the feed go live together, and there is no second workflow and nothing to
   commit. Releases must stop being marked pre-release.
2. **A second workflow on `release: published`** puts the appcast on GitHub Pages. It works for pre-releases. It adds a
   site, a workflow with write access, and a way for a release to be published without its feed.
3. **`appcast.xml` committed to `main`**, read through `raw.githubusercontent.com`. Simple to see, but it needs a
   commit after every publish, and a mistaken early merge offers a version that can't be downloaded yet.

With approach 1 a mistake is safe: a release published as a pre-release by accident is just not offered. Its cost is
that the feed address is built into every copy shipped, so the asset's name and the repository's address have to last.

## Design

### App

- **Package.** Sparkle in `project.yml`'s `packages:`, pinned to the commit of tag 2.11.0
  (`bef2743ccad93e1c04e70c44cd80252d90d2637f`), as the workflow's actions are pinned. The generated project is
  git-ignored, so no `Package.resolved` holds the version for us. Only the `Restorey` target links it, not
  `RestoreyCore` or the agent. Check for a newer version when building starts.
- **XPC services removed** by a build script on archive builds, as Sparkle documents. Restorey holds Full Disk Access,
  and a fault fixed in 2.7.3 used the Downloader service to reach protected files
  ([security changes](https://sparkle-project.org/documentation/security-and-reliability/)). Code we don't use
  shouldn't ship inside this app.
- **`App/Updater.swift`** owns the `SPUStandardUpdaterController` and both delegates. It is created only for the
  installed copy (`App/RestoreyApp.swift:134`), and only when the build has a feed address and a key. Debug builds have
  neither, so `RestoreyDev` never checks. A copy outside Applications never checks either.
- **`UpdateHold`**, in RestoreyCore, decides from an `AgentStatus` and the agent's health whether an update must wait.
  It is pure, so it can be tested.
- **Info.plist keys:**

  | Key | Value | Why |
  | --- | --- | --- |
  | `SUFeedURL` | `https://github.com/jaydenk/restorey/releases/latest/download/appcast.xml` | Release only |
  | `SUPublicEDKey` | The public key | Release only |
  | `SUEnableAutomaticChecks` | `YES` | Check daily without Sparkle's own prompt |
  | `SUAllowsAutomaticUpdates` | `NO` | No silent installs, and no tick box offering them |
  | `SUVerifyUpdateBeforeExtraction` | `YES` | Check the DMG before opening it |
  | `SURequireSignedFeed` | `YES` | The version and notes shown are ours |
  | `SURequireFeedBundleIdentifier` | `YES` | Recommended with signed feeds |
  | `SUAllowsPackageUpdates` | `NO` | We never ship a `.pkg` |

  `SUScheduledCheckInterval` stays at its default, one day. The feed address and key are set in `project.yml`'s Release
  settings, not an `.xcconfig`, where `//` starts a comment and a base64 key can contain it.
- **Menus.** "Check for Updates…" goes in the app menu, under About, and in the status item's menu. When a scheduled
  check finds a version, the status menu gains a line, "Restorey 0.3.1 is available…", which opens Sparkle's window.
  Restorey takes over showing scheduled updates through the gentle reminders API, so no window appears by itself.
- **Settings ▸ General.** One switch, "Check for updates automatically", bound to Sparkle's own setting.
- **Windows.** Sparkle's window counts as an open window in `WindowPresence` while it is up, as the About panel does.
- **Log.** Checks, versions found, holds, installs and errors go to `app.log`.
- **Notices.** Sparkle's licence goes in `THIRD_PARTY_NOTICES` and `App/Credits.rtf`.

### The agent

The agent doesn't change. Whatever replaces the bundle, it already does the right thing.

The app adds one rule. When Sparkle is ready to install, and any plan is running or any restore is under way or
waiting, the app holds the update and continues it when the agent's status shows nothing running. If the agent isn't
answering but a backup may be running (`waitingForRunningBackup`), it holds too. Otherwise it goes ahead.

A backup can still start between the check and the swap, and quitting Restorey during a hold installs at once. Both
fall back to today's behaviour. The hold makes the ordinary case better and nothing depends on it for safety.

It doesn't drain the agent first. That would need new calls and a recovery path for an update that fails half-way, and
it would leave `forget` and `prune` undone, for no gain over waiting.

### Release workflow

1. `scripts/make-appcast.sh <dmg> <version>`, new. It puts the DMG and the version's changelog section, as Markdown, in
   an empty folder and runs Sparkle's `generate_appcast` with the notes embedded, one version, no deltas and the
   release's download address as the prefix. The tool comes from the package Xcode already fetched and checked. It adds
   the minimum macOS version and the Apple silicon requirement from the app itself.
2. The script then checks the result, because a key mismatch is only a warning. It fails unless there is exactly one
   item, with the right build number and address, a signature on the DMG, this app's bundle ID, and a feed signature
   that `sign_update --verify` accepts.
3. In `release.yml` this is a step after "Remove the signing material", with `SPARKLE_ED_PRIVATE_KEY` passed through
   `env:` and piped to standard input. No step traces its commands. A dry run does it too, and keeps no appcast.
4. `gh release create` attaches `appcast.xml` and loses `--prerelease`. It stays `--draft`.
5. `verify-release-signing.sh` checks the framework, `Autoupdate` and `Updater.app` for our team, the hardened runtime
   and a secure timestamp. `verify-bundle.sh` checks the XPC services are gone, and in a Release app that the feed
   address and key are there.

A desk run of `release.sh` is unchanged and makes no appcast.

### Setting up the key, once, by the owner

Done by hand, with no assistant session running the commands or reading the results. Only the public key is ever shared.

1. Download `Sparkle-2.11.0.tar.xz` from Sparkle's releases page and open it. In Terminal, go to its folder.
2. Run `./bin/generate_keys --account restorey`. It keeps the private key in the login keychain and prints the public
   one. The public key is not a secret: it goes in `project.yml`.
3. Run `./bin/generate_keys --account restorey -x "$TMPDIR/restorey-key"`. This writes the private key to a file and
   prints nothing secret. The folder is private to the account and outside the home folder, so Restorey doesn't back it
   up.
4. Run `pbcopy < "$TMPDIR/restorey-key"`. Paste it into a new secret, `SPARKLE_ED_PRIVATE_KEY`, in the GitHub
   environment `release`, and into the password manager.
5. Run `rm "$TMPDIR/restorey-key"`, then `pbcopy < /dev/null`. If a clipboard manager is running, delete its copy.

The key then lives in three places: the login keychain, the password manager and the `release` environment. The
environment admits only `main` and `v*` tags, as for the Developer ID certificate. It does put both signing secrets
behind one GitHub account. Signing the appcast on the owner's Mac instead would separate them, at the price of a hand
step in every release. For a project with one maintainer, the environment is the better trade.

## What the owner sees

- **The first version with Sparkle** has to be installed by hand. 0.1.0 and 0.2.0 can't update themselves.
- **First run.** No prompt. Settings ▸ General shows the switch, already on. Restorey checks once a day while it runs.
- **An update is found.** A line in the menu. Choosing it opens Sparkle's window with the release notes and Install
  Update, Remind Me Later and Skip This Version. After installing, "Install and Relaunch" closes Restorey and opens the
  new one within seconds. The menu briefly says "Updating Restorey’s background process…".
- **During a backup.** After "Install and Relaunch", Restorey says "Restorey will update when this backup finishes", and
  the menu says the same. The backup, its tidy-up and its record finish as usual, then Restorey updates. Sparkle's window
  can be minimised meanwhile. There is no "update now" button; quitting Restorey has that effect.
- **Unsaved changes to a plan.** Restorey asks Save, Don't Save or Cancel, as on any quit. After Cancel, "Check for
  Updates…" offers the install again.
- **Declining.** Remind Me Later asks again after a later check. Skip This Version stays quiet until the next version,
  and checking by hand shows it again.
- **No new version.** Checking by hand says Restorey is up to date. A scheduled check says nothing.

## Failure modes

| What happens | Result |
| --- | --- |
| GitHub can't be reached, or the feed gives 404 | A scheduled check is logged and tried again. A check by hand shows an error |
| The release is published as a pre-release | Not offered. The previous feed stays live |
| The release has no `appcast.xml` | Every check gives 404 until it is fixed. The checklist looks for this |
| `appcast.xml` or the DMG was changed after signing | Refused; the installed version stays |
| The key in the workflow isn't the app's | `make-appcast.sh` fails the run, so there is no draft |
| The app can't be written to | Sparkle asks for an administrator's password |
| The swap fails | Sparkle puts the old app back; the agent carries on if its file is untouched |
| A backup starts just as the swap happens | It finishes its current step, as with a hand-dragged update today |
| A bad release is published | Mark it a pre-release: the previous feed is served again. Copies already updated need a new, higher version; Sparkle refuses to go back |
| The EdDSA key is lost | Ship a new key in a DMG signed with the same Developer ID certificate. Up to 20 days' delay |
| The EdDSA key leaks | It lets someone sign a feed, but they also need to serve it from our releases. Rotate it as above |
| The EdDSA key and the certificate are both lost | Everyone reinstalls by hand |

**The risk to test first.** While it installs, Sparkle keeps a second complete `Restorey.app`, agent included, in
`~/Library/Caches`. The spike found that opening a second copy made macOS point the agent's registration at it, after
which launchd removed the job and backups stopped with no message (`docs/spike-findings.md`, line 16). Sparkle doesn't
open that copy, and the app repairs a wrong registration, so this should be fine. Nobody has tried it.

## Tests

**Automated**

- `UpdateHold`: idle, backing up, restoring, restore waiting, agent not answering, no status yet.
- The updater isn't created for a Debug build, a refused copy, or a build with no feed or key.
- `make-appcast.sh` on a small DMG with a key made for the test: a good feed passes; a wrong key, an altered DMG, a
  wrong address and a missing changelog section each fail. The key never appears in the output.
- `verify-release-signing.sh` fails an app whose Sparkle helper has an ad-hoc signature.
- The bundle checks above, in `ci.sh`.

**By hand, before the rest is built.** In a macOS virtual machine or on a spare Mac, never on the owner's Mac or against
the owner's repositories. A second user account isn't enough, because `/Applications` is shared. It uses a throwaway
key, a throwaway feed, a local repository of test files, and two notarised builds from a branch that is never merged.

1. Update from the first build to the second while idle: the agent restarts on the new version, Full Disk Access is
   still on, no Keychain prompt appears, and the registration still points at `/Applications`.
2. Update during a backup: it waits, then installs by itself.
3. Quit during that wait: it installs, the backup's step finishes, and the next launch is healthy.
4. Restart the Mac afterwards: the agent starts from `/Applications`.
5. Offer a feed signed with the wrong key, and an altered DMG: both are refused.
6. Change the key with a second update, to prove a lost key can be replaced.

If step 1 re-points the registration, stop and come back to this design.

## Changes to the release documents

**`docs/releasing.md`**

- The key setup above, as a new part of "One-off setup", and `SPARKLE_ED_PRIVATE_KEY` in the table of secrets.
- "Cutting a release": the draft also holds `appcast.xml`, and is published as the latest release, not a pre-release.
  The changelog section is now what people read in the update window, so write it for them.
- Dry run: it also makes and checks an appcast.
- "If a key leaks": the EdDSA key, and the rule never to change it and the certificate in the same release.
- A short "Withdrawing a release": mark it a pre-release, then ship a fix with a higher version.

**`docs/release-checklist.md`**

- Step 1: the draft holds `appcast.xml`, and its version, build number and address are right.
- Step 5 stays as it is. A hand-dragged update must keep working, and a draft can't be installed through Sparkle because
  its DMG can't be downloaded signed out.
- Step 6: publish with "Set as the latest release" ticked and "pre-release" not.
- New step 7, straight after publishing: signed out, `releases/latest/download/appcast.xml` gives the new version. Then
  update the owner's own copy from the previous release through "Check for Updates…" and check the same log lines as
  step 5. If it fails, mark the release a pre-release at once.

Step 7 comes after publishing, so a fault in the update itself is found once it is live. The hand run above and the
workflow's checks are what make that acceptable.

`README.md` also needs its "no in-app updater until v1.0" lines replaced, with a sentence on what a check sends.

## Decisions by the owner, 22 Dec 2026

1. **Which release carries it:** 0.3.0. (The draft recommended 0.4.0.)
2. **Pre-release marking:** releases stop being marked pre-release. The app is still a beta, and the release notes and
   README keep saying so; the GitHub marking goes because the hosting needs "latest release" to find them.
3. **Check daily without asking:** yes, with the switch in Settings and a line in the README.
4. **Automatic installs:** left to Claude's judgement. Not offered at first: Sparkle would install them when Restorey
   quits, which skips the wait for a running backup. They can be added once hand-started updates have proved
   themselves.
5. **The update-signing key:** kept in the `release` GitHub environment beside the certificate, set up by the owner by
   hand.
