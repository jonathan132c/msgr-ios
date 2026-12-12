# Secure backups — recovery key, key derivation and request signing

MSGR-9.3-IOS. This is the cross-client secure-backup contract shared with MSGR-9.1-SERVER (which verifies the
signatures) and MSGR-9.2-ANDROID (which must derive the same keys), so a backup made on either client restores on the
other. The vector below is pinned by `RecoveryKeyTests` (MsgrCore), `BackupKeysVectorTests` and
`BackupRequestSignerTests` (MsgrProtocol), which read this file.

MSGR-9.4-IOS adds the archive, its sealed object and the free-tier upload ("Archive" and "Upload" below, pinned by
`BackupArchiveFixtureTests`, `BackupArchiveSealerTests`, `BackupArchiveEligibilityTests` and `BackupRunnerTests`).
MSGR-9.5-IOS adds paid media and provider activation below. Restore and scheduling remain MSGR-9.6-IOS / MSGR-9.7-IOS.

## Recovery key

- 40 random bytes made on the phone (`SecRandomCopyBytes`). They are the key material; the server never receives them.
- Written as 64 characters, 5 bits per character, most-significant bit first, over the alphabet
  `abcdefghijkmnpqrstuvwxyz23456789` (value 0 = `a` … 31 = `9`; no `l`, `o`, `0`, `1`).
- Displayed in 16 groups of 4 characters. Input is case-insensitive and ignores spaces; anything that is not exactly
  64 alphabet characters is refused.
- Shown once during setup and never persisted on the device: not in the Keychain, not in the database, never logged.
  Only what it derives is kept — the backupId, the auth private key's 32 bytes and the archive key (Keychain items
  `backupId`, `backupAuthKey`, `backupArchiveKey`: `WhenUnlockedThisDeviceOnly`, non-synchronizable) — so daily
  backups run without the recovery key.

## Derived keys

All HKDF-SHA256 with an empty salt (LibSignalClient `hkdf`):

| Key          | Input key material | Info                             | Length |
|--------------|--------------------|----------------------------------|--------|
| `backupId`   | the 40 bytes       | `msgr-backup-id`                 | 16     |
| auth key     | the 40 bytes       | `msgr-backup-auth`               | 32     |
| `archiveKey` | the 40 bytes       | `msgr-backup-archive`            | 32     |
| media key    | `archiveKey`       | `msgr-backup-media:<attachmentId>` | 32   |

The auth key's 32 bytes are a libsignal `PrivateKey` (XEdDSA signatures); its public key is `0x05` followed by the
X25519 public key (33 bytes).

## Registration and signed requests

- A backup belongs to the recovery key, not the account: the backup routes are served OUTSIDE device auth and the
  client never sends its `Authorization` header to them (it would tie the backupId to the aci).
- `PUT /v1/backups/auth` (unsigned) with the `X-Backup-Id` header and `{"publicKey": "<standard base64 of the 33-byte
  public key>"}` registers the auth key: 204, idempotent for the same key, 409 when the backupId is registered under
  another key. The derived keys are written to the Keychain only after a 2xx.
- Every later backup request carries:
  - `X-Backup-Id`: standard base64 of `backupId`;
  - `X-Backup-Timestamp`: milliseconds since the Unix epoch, decimal;
  - `X-Backup-Signature`: standard base64 of the libsignal signature over the UTF-8 canonical string
    `<METHOD>\n<path and query>\n<timestamp>\n<lowercase hex SHA-256 of the body>` (an empty body hashes as
    `e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855`).
- The server verifies the signature with `@signalapp/libsignal-client` and answers 401 to a bad signature or a
  timestamp more than 5 minutes off.

## Test vector

### Vector: contract

- recovery key bytes (hex): `000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f2021222324252627`
- recovery key: `aaas ea2e awda qcaj bifs 2diq b6ib cesv cskt nf22 depb yha7 d2ru aijc enuc kjth`
- backupId (hex): `1d35735be65c4f316e4f126dfde2c761`
- auth public key (hex): `05c08c48368553212556fefa28c5fbf52b47d7c2a6f90fe80c55a1dd1699a5d206`
- archiveKey (hex): `3e052c884616801865e10b43e26b18f2c32d3c4ee3fa1ef2b6a5b36de2089d7d`

### Canonical string example

For `PUT /v1/backups/archive?part=1` at timestamp `1700000000000` with an empty body, the signed bytes are the UTF-8 of:

```
PUT
/v1/backups/archive?part=1
1700000000000
e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855
```

## Archive (MSGR-9.4-IOS)

The archive is gzip (RFC 1952) of UTF-8 JSON lines, each ending in `\n`, identical to MSGR-9.2-ANDROID's
`BackupRecords` so a backup made on either client restores on the other:

- first the header `{"v":1,"createdAt":<epoch ms>,"tier":"free|paid"}`;
- `{"t":"conversation","id","kind":"direct|group|self","peerAci"?,"groupId"?,"title","pinned","muted","timerSeconds"}`;
- `{"t":"message","conversationId","senderAci","timestamp","body"?,"quote"?,"status","expireTimerSeconds"?,"attachments"?}`
  — `quote` is the content document's `{timestamp, authorAci, text}`, `attachments` its pointer array, `status` one of
  `sending|sent|delivered|read|failed`;
- `{"t":"reaction","conversationId","targetTimestamp","targetAuthorAci","authorAci","emoji"}`;
- `{"t":"pin","conversationId","targetTimestamp","targetAuthorAci"}`, in pin order (oldest first).

Fields are written in exactly this order (not sorted), optional fields are OMITTED when absent (never `null`), with no
whitespace and `/` and non-ASCII characters unescaped. A pointer's fields are `attachmentId, key, nonce, digest, size,
contentType, fileName?, duration?, viewOnce, width?, height?` (standard padded base64 for the binary ones).

What is archived (`MessageStore+Backup`, `BackupArchiveWriter`):

- every conversation; a message only when it is a text row (never a system row), its insert-derived
  `exclude_from_backup` is 0 (a chat or message timer under one day, MSGR-5.3-IOS), its own timer is not an active
  timer under one day (timer 0 is Off and does not exclude), and none of its files is view-once;
- reactions and pins only of archived messages, named by (`targetTimestamp`, `targetAuthorAci`);
- a quote whose original is not an archived message of the same conversation keeps its `timestamp` and `authorAci`
  with `"text":""`, so an excluded message's text never leaks through a reply;
- settings, sessions, prekeys, identities and keys never: the adapters select no such column.

iOS specifics: msgr-ios keeps no per-conversation mute, so `muted` is always `false`; an untitled conversation's
`title` is `""`; a group conversation's `groupId` is its `groups.id`. In the free tier, a file has a pointer only while its
row still holds the full pointer material (object id, transport key and nonce): once a received file is stored its
transport key is dropped (MSGR-5.5-IOS) and this device's own sent files never keep it, so such a file cannot be
restored from the relay and its message is archived without the pointer. The free tier's pointers restore only while
the relay holds the object (45 days).

### Vector: archive lines

MSGR-9.2-ANDROID's archive-line vector, verbatim; `BackupArchiveFixtureTests` decodes every line through the strict
schema and re-encodes it byte for byte.

```jsonl backup-vector=archive-lines
{"v":1,"createdAt":1760000000000,"tier":"free"}
{"t":"conversation","id":"c1","kind":"direct","peerAci":"2a1f6c0e-8d4b-4c3a-9e7f-5b6a1d2c3e4f","title":"Ana","pinned":true,"muted":false,"timerSeconds":604800}
{"t":"conversation","id":"g1","kind":"group","groupId":"g1","title":"Team","pinned":false,"muted":true,"timerSeconds":0}
{"t":"message","conversationId":"c1","senderAci":"7c9e2b4d-1a3f-4e5b-8c6d-0f1e2a3b4c5d","timestamp":1700000120000,"body":"Yes, reading it now.","quote":{"timestamp":1700000000000,"authorAci":"2a1f6c0e-8d4b-4c3a-9e7f-5b6a1d2c3e4f","text":"Did the draft agreement come through?"},"status":"read","expireTimerSeconds":604800}
{"t":"message","conversationId":"g1","senderAci":"2a1f6c0e-8d4b-4c3a-9e7f-5b6a1d2c3e4f","timestamp":1700000000000,"status":"delivered","attachments":[{"attachmentId":"5b0e4c1a-2f3d-4e6a-9b8c-7d1e0f2a3b4c","key":"ERERERERERERERERERERERERERERERERERERERERERE=","nonce":"IiIiIiIiIiIiIiIi","digest":"MzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzM=","size":48213,"contentType":"image/jpeg","viewOnce":false,"width":1600,"height":1200}]}
{"t":"reaction","conversationId":"c1","targetTimestamp":1700000120000,"targetAuthorAci":"7c9e2b4d-1a3f-4e5b-8c6d-0f1e2a3b4c5d","authorAci":"2a1f6c0e-8d4b-4c3a-9e7f-5b6a1d2c3e4f","emoji":"👍"}
{"t":"pin","conversationId":"c1","targetTimestamp":1700000120000,"targetAuthorAci":"7c9e2b4d-1a3f-4e5b-8c6d-0f1e2a3b4c5d"}
```

## Sealed object

Archive objects are the 12-byte random base nonce followed by the chunked AEAD of
`docs/content-schema.md` (AES-256-GCM, 1 MiB chunks, nonce XOR chunk index, AAD = index ‖ final flag) under
`archiveKey`: `object = nonce ‖ AttachmentCipher.seal(gzip(lines))`. There is no separate digest; every chunk's tag is
the check, so a flipped bit, a dropped chunk or another key fails before anything is read. iOS writes it with
`BackupObjectSealer` straight into a temporary file created with `FileProtectionType.complete`, holding at most one
1 MiB chunk in memory; the chunked-AEAD contract vector (key 0x44 × 32, nonce 0x55 × 12, 1 048 676 bytes of n mod 251
→ 1 048 708 bytes, SHA-256 `2692b291…ddefa`) is re-pinned through this streaming sealer after the 12-byte prefix
(`BackupArchiveSealerTests`).

### Fixture

`Tests/Fixtures/backup-archive-v1.bin` is the sealed archive of the deterministic store `BackupArchiveSeed` (50
messages over four conversations; five excluded — two with a timer under one day, two view-once photos, one in a chat
whose timer is under one day; two attachment pointers; a reply quoting an excluded message; two reactions and a pin),
written with:

- archive key: the vector's archiveKey `3e052c884616801865e10b43e26b18f2c32d3c4ee3fa1ef2b6a5b36de2089d7d`;
- base nonce: 12 bytes of `0x55` (the object's first 12 bytes);
- `createdAt` `1760000000000`, tier `free`, local aci `7c9e2b4d-1a3f-4e5b-8c6d-0f1e2a3b4c5d`.

`Tests/Fixtures/backup-archive-v1.jsonl` is its plaintext lines (after gunzip). A reader proves compatibility in the
DECODE direction — open with the key and the first 12 bytes, gunzip, compare with the .jsonl, decode every line —
because gzip's compressed bytes may legitimately differ between zlib implementations. MSGR-9.2-ANDROID can read both
files as they are.

## Upload (MSGR-9.4-IOS, free tier)

`BackupRunner` (the production coordinator behind Back up now):

1. re-derives the provider from `preferences.backup_active_tier`; an unactivated paid intent or missing paid provider
   refuses "paid tier not active" before anything is built or sent — no free archive is uploaded in its place;
2. reads `backupId`, `backupAuthKey` and `backupArchiveKey` from the Keychain (no recovery key needed);
3. writes the sealed archive into a protected temporary file in a fresh run directory;
4. refuses an object above 104 857 600 bytes (100 MiB, the server's free cap) with "Your backup is larger than the
   free tier allows" BEFORE any request;
5. `POST /v1/backups/upload-url {"contentLength": <object length>}` — signed (`X-Backup-*`), never an `Authorization`
   header — answers `{"uploadUrl", "uploadHeaders": {"content-length"}}` (https only);
6. PUTs the file to `uploadUrl` with exactly `uploadHeaders` through the attachment object transport (the iOS
   background session);
7. ONLY after the PUT answered 2xx records `backup_state = 'on'` and `backup_last_success_at` (v19) in one statement.

The run directory is deleted on every exit, success or failure. The free tier makes no media upload.

## Paid media and activation (MSGR-9.5-IOS)

Setup registers auth, then signs `PUT /v1/backups/tier {"tier":"free|paid"}`. No absent receipt is serialized,
and there is no billing UI. The returned `tier` selects the active provider, even when it differs from the request.
`BackupEnroller` holds its existing setup ownership across registration, activation and commit. Failed activation
commits no new keys or setup. Configured-tier changes use the stored keys and preserve the previous confirmed tier
on failure; changing tier never starts an upload. Activation and backup runs share process-wide ownership.

The forward-only `v21_backup_paid_media` migration (appended after `v20_nicknames`) adds `backup_active_tier` separately from `backup_tier_intent`.
It backfills only established free setups. Legacy paid intent is unconfirmed until explicitly activated.
The settings screen shows the confirmed tier and static errors, reusing the existing cards and sensitive recovery
screen. Pending first backup remains pending until a complete run succeeds.

`AppEnvironment.makeBackupNow` registers `BackupPaidMediaProvider` on the existing `BackupRunner`. The provider pages
`BackupMediaStore.eligible` using the archive's exact message eligibility and ordinary-file role. It checks durable
acknowledgements **before** opening a source. Otherwise it authenticates local encrypted-file chunks and feeds each
verified plaintext chunk directly into `BackupObjectSealer` under
`BackupKeys.mediaKey(attachmentId:)` (canonical lowercase UUID). There is no plaintext media or recovery-key file.
A relay-only source uses the separate device-auth attachment client, verifies the downloaded ciphertext digest
before decryption, and removes its ciphertext download on every exit. Missing files, wrong keys, size mismatches,
digest mismatches and failed tags fail the paid run and discard partial output.

Media is **not gzipped**: `object = randomNonce[12] || chunked-aead-v1(originalBytes, mediaKey, randomNonce)`.
`POST /v1/backups/media/upload-url {"mediaId":attachmentId,"contentLength":sealedLength}` is backup-signed and
requests an HTTPS object target. The exact signed object headers accompany PUT; device Authorization does not.
The media target must include exactly one case-insensitive `content-length` header matching the requested sealed
length; missing, ambiguous or mismatched lengths are refused before any object PUT.
Successful PUT acknowledgements are stored in SQLCipher's `backup_media_uploads`, keyed by `(backup_id, attachment_id)`,
with nonce, whole-object SHA-256 digest, sealed/plaintext lengths and completion time. No key is stored in this table.
They survive retry, service recreation and application restart, including a later archive failure.
Duplicate acknowledgements preserve the original metadata; a database constraint failure is a write failure,
not an ignored successful acknowledgement (`BackupMediaStoreTests`).

Paid archive pointers retain the content-document shape and original metadata. Their `key` is the derived media
key, `nonce` matches the object's prefix, `digest` is SHA-256 of the **entire nonce-prefixed object**, `size` is the
original plaintext size and `viewOnce` is false. Optional metadata is omitted, never emitted as null. A restore reader
must verify that digest and nonce before opening. The archive header says `paid`. Every required pointer must have
a durable completion; a newly encountered or unverifiable file aborts archive creation instead of disappearing.
Only after all required media **and the archive** answer successfully does the runner record On and Last backup.
Partial progress is shown separately as Media saved; retry uploads only missing media.
The displayed completed count applies the provider's plaintext-length check, so incompatible accounting cannot
appear as saved media while the run refuses its pointer.

`Tests/Fixtures/backup-paid-media-v1.json` retains independent HKDF vectors. Production codec tests also calculate
them with CryptoKit, round-trip chunk boundaries, pin the normative AEAD digest and reject tampering. The identical
contract vector is `contracts/vectors/backup-paid-media-v1.json`; the pointer schema is
`contracts/schemas/backup-paid-media-v1.json`. `backup-paid-archive-v1.jsonl` is a structural counterpart fixture with
illustrative digest/nonce values, not evidence of a decryptable media object. Runner/wiring tests verify real objects
and archive pointers against a signature-, timestamp-, header- and length-verifying stub.
`BackupPaidSourceTests` also drives relay download transport, digest and AEAD failures through the production runner;
`BackupPaidRunnerTests` covers corrupt local files and holds media/archive acknowledgements before checking durable
accounting and completion. `BackupTierActivatorTests` holds responses to verify activation and runs cannot interleave.

The DEBUG-only `-msgr-ui-test-paid-backups ready|partial|deny` launch requires a unique `-msgr-ui-test-store <name>`.
It uses the production setup and run factories, persistent SQLCipher and encrypted attachments, a dedicated test
Keychain service, and a verifying HTTP/object stub with persistent request counts. `BackupPaidUITests` exercises
actual terminate/relaunch, partial retry, denied activation, selected accessibility traits and measured control frames.
The stub acknowledges an archive only after strict record decoding and comparison with its persisted granted tier.
Every paid pointer must identify a persisted object whose derived key, nonce, digest and plaintext match the fixture,
including after restart; decrypting the archive alone is insufficient for this proof.
It does not use the older scripted BackupRuns. Execution status is recorded honestly in
`docs/evidence/msgr-9-5-ios/proof-index.json`; source fixtures alone establish no runtime acceptance result.

`contracts/msgr-9-5-ios.yaml` exposes the paid codec/provider and consumes exactly the six assigned handoffs.
`scripts/backup_paid_contract_receipts.py` runs the Lane gate on isolated stores below `.build`, traces the actual
producer/name/consumer pairs passed to registered checkers, binds exact record/schema/vector/engine hashes, mutates
producer and consumer assertions, rejects no-op greens and rehearses publish/read-back. Run it before the receipt
XCTest; a missing, pending or stale receipt deliberately fails that test (the test re-hashes in-repo inputs only;
engine and store hashes outside the repository are checked by the generator when it writes). Mock checks only
field/wire facts.
Proposal worktrees contain the exact schema/vector files, and the fresh publication rehearsal requires the gate's
referenced-file copy as well as byte-identical read-back. Reference resolution does not establish schema validity.
The MSGR-9.6-IOS / MSGR-9.7-IOS expectation fixtures represent expected compatibility, never live implementations.

Runtime checks, actual workflow publication/read-back, live downstream registration, Android restore execution and
Jira Blocks merge prerequisites remain pending until their owning workflow supplies evidence. The upload-once
guarantee covers durably acknowledged objects: an accepted PUT with a lost acknowledgement, or a crash before local
accounting, can require another PUT. A lost tier response after a server-side change is likewise an unresolved
distributed boundary. Restore execution, scheduling, expiry and explicit backup-off lifecycle remain sibling scope.

## Scheduling and turning off (MSGR-9.7-IOS)

**Schedule.** `MsgrAppDelegate.application(_:didFinishLaunchingWithOptions:)` calls
`BackupTaskRegistration.installAtLaunch()` before it returns (never in a DEBUG UI-test launch): it registers the
`BGProcessingTask` `app.msgr.backup` (project.yml: `UIBackgroundModes` includes `processing`,
`BGTaskSchedulerPermittedIdentifiers: [app.msgr.backup]`; `scripts/check_info_plist.sh` and `InfoPlistTests` assert
both) and submits a request with `requiresNetworkConnectivity = true`, `requiresExternalPower = false` and
`earliestBeginDate` = 03:00 local on the next calendar day (`BackupSchedule.nextRunDate`; where a DST change skips
03:00 that night, the next existing time). When the task fires, the handler is resolved from the stored credential
(`AppEnvironment.makeBackupTaskHandler`), reads one `NWPathMonitor` update and the recorded `backup_last_success_at`,
and runs only on a satisfied, non-expensive, non-constrained path (Wi-Fi) when the last success is **older than 20 h**
(or there is none). It ALWAYS re-submits the next 03:00 request — after an upload, a failure or a deferral — before it
completes the task; only an upload or a rule-based deferral completes it as a success. An expiry cancels the run.
That cancel, like Turn off's stop, also interrupts an in-progress archive build at its next message page
(MSGR-11.169-IOS), so neither waits out the whole build.

**One coordinator.** The task and Back up now share ONE construction (`AppEnvironment.makeBackupRunning` →
`LiveBackupRunning.runCoordinator`, BackupRunWiring.swift): the same `BackupRunner`, always with the paid media
provider, so the tier is re-derived from the stored preferences and a scheduled paid run uploads its media. The runner's
process-wide single-flight makes a manual and a scheduled run overlap into ONE upload (the loser is `.busy`). A busy
runner, unconfigured backups, unreadable keys (a locked phone: the keys are WhenUnlockedThisDeviceOnly) and a paid tier
without its provider are failures, never a successful no-op.

**Privacy row.** While the stored state is On, the Privacy screen signs `GET /v1/backups/info` (no device credential)
on every appearance and shows `On · last backup <relative>` from its `archiveUpdatedAt` (the server-verified time of the
last stored archive; `PrivacyRowPresenter.secureBackupsValue` / `relativeTime`: "just now", "N minutes ago",
"N hours ago", "yesterday", "N days ago"). The row's state still comes only from the recorded success; the server's
answer never turns Off or Pending first backup into On.

**Turn off.** The configured screen's Turn off backups raises a confirmation naming the consequence ("Turning backups
off deletes the stored copy. It can't be recovered, and this phone stops backing up.") and only Turn off and delete
proceeds. `BackupDisabler`, strictly in order:

1. `BackupRunGate.shared.stop()`: new runs are refused (`.busy`), the in-flight run (manual or scheduled) is cancelled,
   and Turn off waits until it has ENDED. The runner re-checks the gate before the upload-url request, before the PUT
   and before recording success, so a stopped run sends nothing further and a PUT that answered after the stop never
   records On (`.recordFailed`) — no late completion can recreate the deleted backup or report it as current.
2. Signed `DELETE /v1/backups` (no body, no device credential). 204 — or 404, the server no longer has it — is deleted.
   Any other answer, a transport failure, unreadable keys or setup / a tier change in flight is `.notDeleted`: keys,
   preferences and the last success are untouched and the screen says "Couldn't delete your stored backup, so backups
   are still on. Check your connection and try again." (no automatic retry; Turn off stays available).
3. Only then `backup_state` Off (intent and active tier cleared) and the three derived Keychain items (`backupId`,
   `backupAuthKey`, `backupArchiveKey`) deleted. If that cleanup fails the server copy is already gone and the screen
   says so without claiming backups are off (`.cleanupIncomplete`); Turn off again completes it.

The gate is resumed on every exit. Pinned by `BackupRunnerCancelTests` (red against the pre-gate runner),
`BackupDisablerTests`, `BackupLifecycleRoutesTests`, `BackupScheduleTests`, `BackupTaskHandlerTests`,
`BackupTaskRegistrationTests`, `BackupLifecycleTests`, `BackupSetupModelOffTests` and `BackupOffUITests`
(`-msgr-ui-test-backups off-success|off-fail|info-on`).

`contracts/msgr-9-7-ios.yaml` exposes nothing and consumes `msgr-server-backups-info-response-v1`,
`msgr-server-backups-delete-v1`, `msgr-ios-backup-coordinator-v1` and `msgr-ios-backup-paid-media-v1`, superseding
MSGR-9.4-IOS's expectation fixture. `scripts/backup_lifecycle_contract_receipts.py` gates each selected upstream record
against this candidate on isolated store copies, replays producer- and consumer-side breaks and rehearses publish /
read-back into `docs/evidence/msgr-9-7-ios/contract-receipts.json`, pinned by `BackupLifecycleContractReceiptsTests`.
The OS actually firing the task on a device, locked-phone Keychain behaviour and a live round trip against the deployed
server remain in their existing device / post-publication proof classes; no local test claims them.

## Restore (MSGR-9.6-IOS)

**Where.** Registration's Restore from backup step (`RegistrationRestoreScreen` / `RegistrationRestoreModel`), shown
after the device is registered and BEFORE the shell installs its services: Skip, or a restore that the user continues
from, hands the credential to `ShellView.installRegistration`, whose `makePreKeySetup` makes this device's prekeys new
(MSGR-4.4-IOS). The step is the sensitive `.recoveryKey` screen. The key is typed as 16 groups of 4 (case-insensitive,
spaces ignored, characters outside the alphabet refused, a full group moves focus on, a pasted key spreads over the
empty groups, never over a filled one); it lives only in the model's memory and is cleared on success, Skip and Continue. The restored messages from
the registered account's aci become outgoing rows, so restore assumes re-registration keeps the aci.

**Download.** `BackupRestorer` derives the keys from the typed key (`BackupKeys`), signs `GET /v1/backups/info` with
the derived auth key (never a device credential), and GETs the presigned `archiveDownloadUrl` (https only) through the
attachment object transport, that download signed with the same derived auth key (`signedBackupGet`: the `X-Backup-*`
headers over `GET`, the presigned URL's exact path and query and an empty body; an object store ignores them, the
server can verify them; a transport that cannot send them refuses rather than sending the GET unsigned). 404 / 401 on info (no backup filed under that key's backupId) and a first chunk that does
not open both read "That key doesn't open a backup"; no `archiveDownloadUrl` is "nothing to restore yet"; a transport
failure or 5xx is a download failure, distinct from every decrypt failure.

**Verify and stage.** `BackupReader` reads the object one sealed chunk at a time (one chunk of lookahead, so the last
chunk is opened final), opens it with `ChunkOpener` under `archiveKey` and the object's first 12 bytes, gunzips it
through the streaming `GzipDecoder` (RFC 1952, one member, CRC-32 / ISIZE trailer checked) and decodes every line with
the strict schema; the first line must be the `v` 1 header. Every record is written as a line to a protected
(`FileProtectionType.complete`) staging file in a fresh `restore-*` run directory. Working memory is a couple of chunks
and one line (at most 4 MiB), never the archive. The first chunk failing is a wrong key; a later one — the final chunk
included, or a dropped / truncated one — is a damaged backup; an invalid line anywhere is an invalid archive.

**Atomic import.** Only after the whole archive verified is the staging file streamed into ONE GRDB write transaction
(`MessageStore.importRestoredBackup`, `BackupImportWriter`): conversations (archive ids kept; `self` onto the
note-to-self row; a direct conversation with no outgoing message stays a message request — `request_state` `pending`,
the envelope path's rule — so a restore never accepts a stranger's request; a group also gets a placeholder `groups` row — no key, `server_confirmed` 0 — so the next member's
`groupKey` fills it), messages (the local aci's are outgoing: `sending` / `failed` → pending, else as archived;
others incoming: `read` stays read, else delivered; a timer of a day or more expires `timer` after the timestamp once
sent or read), attachment pointer rows (`pending`, holding the pointer's id, key, base nonce and digest), reactions and
pins (in archive order). A reaction or pin naming a message the archive does not hold, a duplicate id or a cancellation
rolls the whole transaction back. Corruption, a wrong key, an invalid record, a failed download or a cancellation
therefore import NOTHING, and a preexisting store stays row-for-row as it was. Sessions, prekeys, identity keys,
preferences and Keychain items are never written. The run directory and the downloaded object are deleted on every
exit; one backup operation runs at a time (`.busy`). A process killed mid-restore never reaches that cleanup, so every
restore and every backup run, once it holds the one-operation ownership and before anything else, sweeps the
`restore-*` and `backup-*` directories an earlier killed run left in the work directory (`BackupWorkDirectory`); a
refused (`.busy`) attempt sweeps nothing.

**Media.** After Continue, the media pass (`BackupMediaRestore.run`) fetches the restored pointers:

- free tier — each pointer is a relay attachment kept 45 days, fetched with the new device credential like a received
  file (digest verified before decrypting, re-sealed into the encrypted attachment store). A 404 — the relay no longer
  holds it — marks it `failed`, the explicit unavailable-media state; the message text stays. Offline / 5xx leaves it
  `pending`;
- paid tier — each pointer is a backup media object: signed `GET /v1/backups/media/{id}/download-url`, the presigned
  GET, then `BackupPaidMedia.open`'s checks under the CONTRACT-DERIVED `mediaKey(attachmentId:)` (never the key the
  pointer carries), with the object's digest and nonce prefix checked before decrypting and the plaintext length
  checked — streamed from the downloaded file one chunk at a time, never the whole object in memory; any failure is
  `failed` (unavailable), never lost text.

The restored rows are also what the regular `AttachmentDownloader` selects, so the pass shares the process's ONE
`AttachmentDownloadClaims` (`AppEnvironment.attachmentDownloads`): `restore` reserves every restored pointer before it
returns — before registration continues and the shell's downloader can start — and the pass releases each one once it
decided it (all of them when it stops or is cancelled; a pass that never runs releases its reservation). The downloader
never fetches a paid object as a relay attachment, whose 404 would fail the row, nor a free one twice; a free pointer the
pass left `pending` is the downloader's once released.

Pinned by `BackupReaderTests`, `BackupAndroidFixtureTests`, `BackupRestorerTests`, `BackupRestoreRoundTripTests`
(archives from the production free and paid coordinators), `BackupRestorePaidMediaTests`,
`BackupRestoreMediaClaimsTests`, `MessageStoreRestoreTests`,
`BackupRestoreRoutesTests`, `RegistrationRestoreWiringTests`, `RegistrationRestorePresenterTests` and
`RegistrationRestoreUITests` (`-msgr-ui-test-backups restore-success|restore-wrong-key`, a scripted service that accepts
only the vector key). `Tests/Fixtures/backup-archive-android-v1.bin` + `.jsonl` is the Android-shape twin of the iOS
fixture: the archive-line vector above, verbatim, sealed by `BackupArchive.seal` under the vector archive key with the
0x55 × 12 nonce.

`contracts/msgr-9-6-ios.yaml` exposes nothing and consumes `msgr-server-backups-info-response-v1`,
`msgr-server-backups-media-download-url-response-v1`, `msgr-ios-backup-archive-v1`, `msgr-ios-backup-paid-media-v1`,
`archive-header`, `archive-conversation`, `archive-message`, `archive-reaction`, `archive-pin` and `chunked-aead-v1`.
`scripts/backup_restore_contract_receipts.py` gates each selected upstream record against this candidate on isolated
store copies, replays producer- and consumer-side breaks and rehearses publish / read-back into
`docs/evidence/msgr-9-6-ios/contract-receipts.json`, pinned by `BackupRestoreContractReceiptsTests`. A restore on a
physical device against the deployed server is the manual procedure in docs/manual-tests.md (MSGR-9.6-IOS); no local
test claims it.

## Linked devices (MSGR-32.15-IOS)

A linked iPad never holds backup keys and never sets up, copies, prints, restores or turns off a backup: only the phone
does. `SettingsRowBuilder.secureBackupsSurface(in:)` decides, from the account mode alone (never the size class), what
the Secure backups row opens. On a linked device the Privacy row reads "Managed on your phone" and opens
`LinkedBackupStatusScreen`: one status card and "Secure backups and your recovery key are set up and managed on your
phone. This iPad can't change them." Its model (`LinkedBackupStatusModel`) is built from a `PhoneBackupStatus` and holds
no enroller, pasteboard, printer, runner or restorer, so the shell's `SecureBackupsFactory` — and with it a recovery key,
setup or restore — is never built there. It shows no key, so it is not a `.recoveryKey` sensitive screen.

The status is `.unknown` today and reads only "Managed on your phone": the phone's backup state is never sent to a linked
device (docs/linked-account-state.md lists "backup state" under "Never an event", and every `/v1/backups` route except
`PUT /auth` is signed with the backup key, which never leaves the phone). Showing the iPad's own stored `backup_state`
would be wrong (it is always Off there); a real On / Off needs a new account-state kind across the server, Android and
desktop. The phone, an iPhone Duo included at any width, keeps the whole flow above. Pinned by
`LinkedBackupStatusModelTests`, `SettingsRowBuilderTests`, `LinkedSettingsWiringTests` and `LinkedSettingsSizeClassTests`.
