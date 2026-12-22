# Sparkle hand test on a spare Mac: results

22 Dec 2026. The test the [in-app updates design](../../superpowers/specs/2026-12-22-in-app-updates-design.md) asks for
"by hand, before the rest is built". Run on birdseye (Apple silicon, macOS 27.2.1, no Restorey installed before),
over ssh, with the owner's account logged in at its screen. No real repository was involved and setup was never run.

**Result: tests 1 to 4 passed. The design's main risk did not happen.** Still to do, at the screen: an update during a
backup, Full Disk Access surviving an update, and a restart. The key-change test was not prepared.

## Materials

Two throwaway builds from the branch `spike-sparkle` (local, never to be merged): 0.2.90 (build 9001) and 0.2.91
(build 9002). Release bundle ID, Developer ID signed, notarised and stapled (four submissions to Apple, all accepted:
the release script submits the app and then the DMG for each build). Sparkle 2.11.0 without its XPC services. A
throwaway EdDSA key, a feed served from `127.0.0.1:8123`, a second feed signed with a different key, and a DMG with one
byte changed. The builds check at launch and download and stage by themselves; the procedure is in
[test-procedure.txt](test-procedure.txt), and the logs are [the app's](birdseye-app.log.txt) and
[the agent's](birdseye-agent.log.txt) (times in UTC).

## Test 1: does Sparkle's second copy of the app disturb the agent's registration? No.

- 04:47:15 0.2.90 launched on a clean Mac. It registered the agent at launch with no setup step
  (`Agent health: notFound … → register`, `Registered the agent; status is now enabled`).
- 04:47:16 the update was staged: a complete `Restorey.app` under
  `~/Library/Caches/com.jaydenkerr.restorey/org.sparkle-project.Sparkle/Installation/…`.
- Staged for 5 minutes 25 seconds. The agent kept pid 70560, `runs = 1`, and `lsof` showed its file at
  `/Applications/Restorey.app/Contents/Helpers/RestoreyAgent.app/Contents/MacOS/RestoreyAgent` throughout.
- 04:52:41 the app's process was ended, which triggers the install. Sparkle swaps the two apps in place, so for about
  4 seconds the running (old) agent's file was the copy in Caches. At 04:52:44 the agent logged `This agent's
  executable was replaced by an update…` and exited with status 0; at 04:52:45 launchd started pid 71054 from
  `/Applications`. The job was never missing, and no `LWCR update` or exit code 78 appeared.
- Checked before the app was opened again, so the app could not have repaired anything: version 0.2.91 (9002),
  agent running from `/Applications`, Sparkle's cache empty.
- 04:53:16 the new app opened: `Agent health: enabled, 0.2.91 (9002) at /Applications/… → none`.

## Test 2: install and relaunch while the app is running (the design's route). Passed.

- 0.2.90 put back by hand; 04:54:17 staged; 04:55:50 `installing and relaunching now`, and the new app started in the
  same second.
- The new app met the old agent: `Agent health: enabled, refused for its signature (its file was replaced while it
  runs) … → waitForReplacedAgent`. It waited and did not re-register.
- 04:55:55 the agent restarted by itself as pid 72002 from `/Applications`; 04:56:03 `→ none`.

## Test 3: a feed signed with the wrong key is refused. Passed.

`SUSparkleErrorDomain 1000 "The update feed is improperly signed and could not be validated…"`, caused by 3002
`EdDSA signature does not match`. No download; the app stayed 0.2.90 and the cache stayed empty.

## Test 4: an altered DMG is refused. Passed.

Found, downloaded, then `SUSparkleErrorDomain 4005 "The update is improperly signed and could not be validated…"`.
Never staged; the app stayed 0.2.90.

Across all four tests `app.log` has no `reregisterAfterDrain`, `Re-registered the agent` or `before re-registering`
line: the registration never needed repair.

## What this changes in the design

1. Sparkle's swap is atomic, so the **old** app, with the running agent's file, sits in Caches for a few seconds
   before it is deleted. The design mentioned only the new copy there. It did no harm: the agent's own check for a
   replaced executable handles it.
2. `generate_appcast` did not add an Apple silicon requirement to the feed, only the minimum macOS version. The design
   says it adds both; `make-appcast.sh` will have to add it or the claim goes.
3. `generate_appcast` leaves an extracted `Restorey.app` in `~/Library/Caches/Sparkle_generate_appcast`. In the release
   workflow that is a throwaway runner. It must not be run on a Mac where Restorey is installed without cleaning that
   up, because a second copy of the app is what broke the registration in the earlier spike.
4. Sparkle's `didExtractUpdate` also fires when the file is then refused. The proof an update passed its checks is the
   staged callback.
5. Replacing the app over ssh was not blocked on birdseye; the builds were installed with `ditto`.

## Not tested

- An update during a backup, and Full Disk Access surviving an update: both need Full Disk Access granted at the screen.
- A restart of the Mac afterwards.
- Changing the EdDSA key with a second update.
- Sparkle's windows: these builds show none.
