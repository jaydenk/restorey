# Task 6b report: the backup listings are encrypted; only the agent opens them

Status: DONE_WITH_CONCERNS (concerns at the end)
Commit: 90acc8fa9a6d2bc2b27af8b6d74e3f803eefe54b "Browse: the backup listings are encrypted; only the agent opens them"

Final run (`swift test --filter "SnapshotIndexTests|BackupTreeTests|IndexStoreTests|IndexRunnerTests|StatusPathPurityTests|RestoreBrowserTests|AgentStateTests|MessagesTests|RecoveryKitDocumentTests|HelperResponderTests|DiagnosticReportTests|InMemorySecretStoreTests|CacheClearRunnerTests|SnapshotListRunnerTests|SnapshotListingTests"`):
- Test run with 121 tests in 8 suites passed after 6.186 seconds.
- Test run with 148 tests in 7 suites passed after 184.005 seconds.
App build (no new files, so no xcodegen): `** BUILD SUCCEEDED **`, and no warnings in the files touched.

## On-disk format as built (`SnapshotIndex.formatVersion` = 2)

- Clear header, 104 bytes: `RLSE` (4) | format version u32 little-endian (4) | snapshot ID, 64 ASCII bytes | 32 random bytes chosen per file (`SecRandomCopyBytes`).
- Body: the lzfse stream (inner format unchanged apart from its version: `RLST`, version 2, snapshot ID, records, end mark + count) cut into chunks of exactly 1 MiB (`chunkSize` = 1 << 20) of compressed bytes, the last chunk 0...1 MiB. Each stored as AES-256-GCM ciphertext + 16-byte tag, no nonce. An empty listing still has one (last) chunk.
- Chunk key: HKDF<SHA256>(input key material = the plan's 256-bit listing key, salt = the header's 32 random bytes, info = "Restorey backup listing" + plan UUID bytes) -> 32 bytes. A fresh key per file.
- Nonce (12 bytes): the first 4 random bytes of the header | chunk number u64 big-endian. Counter checked by `precondition(chunkNumber < UInt64.max)`.
- Authenticated data per chunk: the whole 104-byte clear header (magic, version, snapshot ID, random bytes) | plan UUID (16 bytes) | chunk number u64 BE | last-chunk flag (1 byte, 1 or 0).
- Last-chunk rule: the reader treats a chunk as last when no more than one full chunk (1 MiB + 16) remains; the writer seals a chunk as not-last only when more compressed bytes already follow it, and seals the last one only in `finish`. So a file cut at a chunk boundary ends on a chunk sealed as not-last and fails.
- Errors: no file, too short for magic+version, wrong magic (including every pre-encryption file, which is a bare lzfse stream) -> `.unreadable`; other version -> `.wrongVersion`; header names another backup -> `.wrongSnapshot`; anything failing authentication (wrong key, another plan, a forged header, altered byte, truncation, reordering) -> new case `.unauthentic`.

## Key lifecycle

- `SecretKey.listingKey(UUID)`, account `plan.<id>.listing-key` (so `deleteAll(planID:)` removes it with the plan, in both the Keychain and in-memory stores). Stored as base64 text (the store holds strings); `SnapshotIndex.makeKey/text(of:)/key(fromText:)`.
- `PlanRunner.listingKey(planID:creating:)`: synchronous on the runner actor (read, then make+write with no suspension point), so two reads can't make two keys. Keychain reads on the runner actor follow `prepare`'s existing pattern. Made only when a listing is about to be written (`listIntoIndex`); before that, `creating: false`. A stored value that isn't a 32-byte key is replaced when writing. Keychain failure -> `AgentError.operationFailed` sentence ("Restorey couldn't get the key it keeps this plan's backup listings safe with from the Keychain (Keychain error N: message).") and no file is written; the sentence names neither the key nor the account.

## Agent and app flow

- `IndexStore.isWhole` replaced by `IndexStore.open(caches:planID:snapshotID:key:) -> Data?`: marks used, decrypts and authenticates every chunk, returns the compressed stream; anything that doesn't open (no key, other key, damaged, old format) is removed so it is read again. Holds the compressed stream only (about 21 MB), never the listing decompressed.
- `indexSnapshot`'s "already here" path now uses `open` with the plan's key (it previously decompressed and parsed in the agent).
- New `PlanRunner.loadIndex(_:) -> Data`: `indexSnapshot(request, for: .window)` (so the window's cancel and close still stop it, unchanged), then opens the listing and returns the bytes; tries twice in case the file vanished between (Clear, prune). `AgentState.loadIndex` (refused while draining / unknown plan via `requireRunnable`) replaces `AgentState.indexSnapshot`.
- XPC: `AgentXPC.indexSnapshot` replaced by `loadIndex(_ request: Data, withReply:)`, whose reply `Data` is the raw lzfse stream (no JSON/base64). Agent side `respondWithBytes`; app side `call(timeout:decode:)` (the existing JSON `call` now forwards to it). Log line: "Sent the contents of backup <8 chars> of plan <uuid> to the app's Restore Files window: N bytes (s)".
- App: `RestoreFilesModel.loadContents` asks `loadIndex`, then `SnapshotIndex.parse(compressed:expecting:)` + `BackupTree` in a detached task. The app no longer computes the path or opens the file.
- Reader API: `SnapshotIndex.decrypt(_:key:planID:expecting:)` / `decrypt(contents:...)`, `parse(compressed:expecting:)` (pure, checks snapshot ID), `readPacked`/`read` now require `key` and `planID`.

## Every place that enumerates or switches over secrets, and what was done

- `SecretKey.account`, `.planID`: new case added.
- `SecretKey` Codable: decoding has no form for it (unknown type -> DecodingError, tested for "listingKey" and "listing-key"); encoding throws `EncodingError`. So the app can't send it in `SavePlanRequest`/`CredentialProbeRequest`, and nothing can encode it into a reply.
- `AgentState.savePlan` (and so `PlanSecrets` snapshot/restore): explicit refusal of a `.listingKey` entry (defence in depth, since the decoder already refuses). `PlanSecrets` reads/restores only the submitted keys, so a save (successful or failed) never touches the listing key; tested that an ordinary save leaves it unchanged.
- `AgentState.probeRepository` / `credentialKeys`: unchanged; `Plan.credentialKeys` does not include it, so it isn't a credential, can't be probed, and its absence never marks a plan incomplete.
- `AgentState.recoveryKit` / `RecoveryKitSecrets` / `RecoveryKitDocument`: built from `plan.credentialKeys` + check-in URL; unchanged. Tested: the kit's keys equal `credentialKeys` and no value contains the key text.
- `HelperResponder.name(of:)`: case added ("listing key") for exhaustiveness; the helper's request kinds are only `repositoryPassword` and `s3Credentials`, so it never reads it. Test: with a listing key stored, both answers and a refusal reason contain no key text. `Agent/HelperMode.swift` needs no change (it maps two command names to those two kinds).
- `StorageForm.label(for:kind:)`: case added (never shown; no form has the field).
- `RestoreCommands.secretName`, `ResticCommandText.placeholder`: have `default:` branches; they are only ever called with `credentialKeys`/variables, never the listing key. No change.
- `PlanRunner.redactorAndEnvironment` (`Redactor`): reads an explicit list (password, S3 keys, environment values, check-in URL). The listing key is not added: it is never given to restic or written to any log, so there's nothing to redact. Test searches captured agent log lines and every run-log file for the key text.
- `CandidateSecrets`: only filled from decoded `CredentialProbeRequest`s, which can't name it.
- `deletePlan` -> `secrets.deleteAll(planID:)`: removes it by prefix (tested in InMemorySecretStoreTests and end to end in IndexRunnerTests); `KeychainSecretStore.deleteAll` lists every account and deletes by prefix, so it is covered without change.
- `DiagnosticReport`: built from logs, crash files and plan settings; no Keychain read, and the listings folder in Caches isn't included. No change.

## Decisions the design didn't settle

- Per-file derived key (HKDF from 32 random header bytes) on top of the 4-byte random nonce prefix: with "keep new backups ready" a plan can write thousands of listings a year under one key, and 4 random bytes alone give about a 1% chance of a (key, nonce) collision after ~9,000 files, which would be catastrophic for GCM. This deviates from the design's "the clear header holds ... the nonce prefix" (it holds 32 random bytes, of which 4 are the nonce prefix). The design text should be updated (Task 7).
- Separate outer magic `RLSE` from the inner `RLST`, so an old unencrypted file is plainly "unreadable" and the two layers are never confused.
- The whole clear header is in every chunk's authenticated data (not only magic/version/snapshot), plus plan UUID, chunk number and last flag.
- New error case `SnapshotIndexError.unauthentic` rather than reusing `unreadable`, so tests can tell authentication failure from a missing file; the window's sentence is the same for all.
- "Already indexed"/whole check = decrypt-and-authenticate only, no decompress/parse in the agent (the brief says not to hold the decompressed listing in the agent). Sound because the last chunk is sealed only by `finish`, which runs only after restic exited 0 and the end mark was written; the app's parse still checks the end mark and count.
- `loadIndex` wraps `indexSnapshot` (one call for the model) rather than a separate step; the old `indexSnapshot` XPC call and `AgentState.indexSnapshot` were removed (app and agent ship together). The runner's `indexSnapshot` stays for the setting and tests.
- A Keychain error while checking an existing listing stops the request with the sentence instead of discarding the file (only a missing key discards files).
- Not added to the `Redactor` (see above).
- The flushForTesting helper seals its data as a complete encrypted file without the inner end mark, so the inner stream's "truncated" check stays testable.

## XPC size

Apple's documentation states no maximum for NSXPC `Data`. An Apple DTS engineer on the developer forums says data of this size travels out of line (Mach OOL memory), with an undocumented inline threshold around 16 KiB: https://developer.apple.com/forums/thread/850497 and https://developer.apple.com/forums/thread/745292. I couldn't check a 21 MB reply across a real NSXPCConnection, since the app can't be run here.

## Tests

TDD: the SnapshotIndex tests were written first and failed to compile (missing API) before the format was implemented. The agent tests were written before the agent code, but the target couldn't compile until both existed, so they were first run once the code was in. To show they catch real faults I ran a mutation check: with `IndexStore.open` not decrypting and `listingKey` always making a new key, `aListingWhoseKeyWasReplacedIsReadAgain`, `aListingFromBeforeEncryptionIsReadAgain` and `theKeyIsMadeOnceAndKeptForThePlansListings` all failed (5 issues). Then I restored the originals.

Added: round trip with a key and no names in clear; decrypted contents parse to the same entries; empty listing has one chunk; several-chunk (> 3 MiB, random printable names) round trip; wrong key; another backup, another plan, forged header; one flipped byte in magic, version, snapshot ID, random bytes, ciphertext, a tag, the last tag; truncation at 0, 1, header, a chunk boundary, mid-chunk, last byte; two chunks swapped; two files under one key have different random parts and ciphertexts; old-format file refused; later version refused; key text round trip. Agent (real restic): the app's request returns bytes that parse to what restic lists, and the key text isn't in agent log lines, run logs or the reply; refused while draining and for an unknown plan (no key made); key made once and reused across listings; replaced key -> discarded and read again; deleted key -> new key, read again; pre-encryption listing replaced; delete plan removes key and listings; recovery kit excludes the key and a save can't set it or change it; a Keychain failure stops the read with no file. IndexStore: open decrypts, marks used, removes what doesn't open. Helper: answers and refusal without the key. Secret key coding and account and deleteAll.

## Concerns / not verified

- The app wasn't run (not permitted), so the 21 MB XPC reply and the window's behaviour end to end aren't verified beyond the build.
- The design document's encryption paragraph and the plan's Global Constraints still describe the earlier format/flow; I didn't update them (the commit is limited to RestoreyCore, App, Agent). Task 7 should change "the clear header holds ... the nonce prefix" to describe the 32 random bytes and the per-file derived key.
- An agent and app from different builds won't agree on the call (`indexSnapshot` was removed and `loadIndex` added). They ship in one bundle, so this only matters if a stale agent is running. The app would see the call fail and show the sentence.
- `SnapshotIndex.decrypt` reads the whole file into memory (about 21 MB) and produces a second copy of the same size, so about 42 MB peak for a moment.
