# Linked-device history transfer, v1 (MSGR-7.6-IOS)

The contract between the phone (producer, MSGR-7.6-IOS) and the desktop importer (consumer, MSGR-12.8-DESKTOP) for
moving message history to a device that just linked. Machine-readable parameters and the retained encrypted producer
vectors: `contracts/schemas/linked-history-transfer-v1.json` (published with `contracts/msgr-7-6-ios.yaml`). Every
vector there is reproduced by the production codecs in `Tests/MsgrProtocolTests/LinkedHistoryTransferVectorTests.swift`.

The v1 provisioning envelope (`docs/provisioning.md`) is unchanged: it never carries an archive key. No recovery key
(`docs/secure-backups.md`) is involved anywhere in this flow.

## Consent

1. The phone links a device as before (`DeviceLinker`, which now returns the `LinkSession`: aci, link code, the
   scanned address and link-session public key; the shell keeps it in memory only).
2. Once the new device appears in `GET /devices`, the Linked devices screen asks **Transfer message history?** with
   **Transfer history**, **Start fresh** and **Cancel** (`LinkedDevicesModel.pendingHistoryDevice`). While a
   decision is being carried out, Link new device is disabled, so no second link (and no second dialog) can start.
3. Nothing leaves the phone without one of the first two choices, and only for the device that link added:
   - **Transfer history** — the archive below is built, uploaded, and its one-time key sealed to the new device.
   - **Start fresh** — a decision envelope with `"decision":"startFresh"` and no archive fields; no archive or key
     exists.
   - **Cancel** (or no choice) — nothing is sent; the importer times out and starts with no history.
4. Before either decision is relayed the phone re-reads `GET /devices`; a device that is no longer linked (unlinked,
   revoked) gets nothing (`recipientUnavailable`). For **Transfer history** it is read before the export AND again
   after the last part is uploaded, before the one-time key is consumed, so an unlink during the upload still leaves
   the device without a key. One decision per link session.

## What is carried

- **All text**: every `kind = 'text'` message of every conversation (message requests included), oldest first, each
  once. System rows are local notices and are not carried. Attachment messages are text entries (body = caption).
- **Never disappearing messages**: the manifest has no timer or expiry, so a message with a disappearing-message timer
  (`expire_timer_seconds` non-zero, even while it waits to be read) or an expiry (`expires_at` set, including one
  already past but not yet swept) stays on the phone with its files; a timer of 0 (Off) is an ordinary message.
- **Media of the last 45 days**: `mediaCutoff = linkSessionStart − 45 × 86 400 000 ms`; a file is carried when its
  MESSAGE timestamp is `>= mediaCutoff` (a message at the cutoff millisecond is in, one a millisecond earlier is not)
  and it is a `stored`, non-view-once, ordinary (`role = 'file'`) attachment. Older media, pending / failed /
  consumed files, view-once photos and link-preview thumbnails stay on the phone.

## Key exchange (the decision envelope)

Sealed to the link-session public key the new device showed in its QR code and relayed with
`PUT /provisioning/{address}` (`ProvisioningEnvelopeBody`: `ephemeralPublicKey`, `nonce`, `ciphertext`):

1. a fresh ephemeral libsignal key pair; 2. libsignal `keyAgreement` with the link-session public key;
3. HKDF-SHA256 over it, empty salt, info **`msgr-history-transfer`** (distinct from `msgr-provisioning`), 32 bytes;
4. AES-256-GCM, random 12-byte nonce, no AAD; `ciphertext` = ct ‖ 16-byte tag.

Plaintext, UTF-8 JSON in exactly this key order, no whitespace, `/` unescaped:

| key | type | present |
| --- | --- | --- |
| `v` | number, `1` | always |
| `decision` | `"transfer"` \| `"startFresh"` | always |
| `aci` | string, the account | always |
| `deviceId` | number, the new device's id | always |
| `linkCode` | string, this link session's one-time code | always |
| `archiveId` | string | `transfer` only |
| `archiveKey` | base64 of the 32-byte one-time key | `transfer` only |
| `indexAttachmentId` | string, where the index part was uploaded | `transfer` only |
| `indexDigest` | base64 SHA-256 of the index part's ciphertext | `transfer` only |
| `expiresAt` | number, ms-epoch | `transfer` only |

Absent fields are omitted, never `null`. The importer accepts the decision only when `aci`, `deviceId` and
`linkCode` equal its own (`HistoryTransferEnvelope.open(_:with:expecting:)`); anything else — another account,
device or session, a wrong key, a tampered body, a malformed plaintext — is refused.

## Archive

- **Parts.** Part 0 is the manifest; part *n* (1 …) is the *n*-th media file's plaintext; the **index part** (key
  index `4294967295`) is written and uploaded last.
- **Part keys.** `HKDF-SHA256(archiveKey, salt: empty, info: "msgr-history-part" ‖ index as big-endian uint32)`,
  32 bytes. Each part is sealed with the chunked AEAD of `docs/content-schema.md` (1 MiB chunks, AAD = chunk index ‖
  final flag) under its own key and the all-zero 12-byte base nonce (each part key seals exactly one plaintext), so a
  swapped, re-ordered, dropped or truncated part never opens.
- **No plaintext staging.** Media is read from the encrypted attachment store chunk by chunk and each verified chunk
  is re-sealed straight into the part file; parts are ciphertext on disk (`<i>.sealing`, renamed to `<i>.part` when
  complete) and at the relay.
- **Transport.** Each part goes up through `POST /attachments/upload-url` + the presigned PUT (the relay sees only
  ciphertext, ≤ 100 MiB per part). The importer downloads with `GET /attachments/{id}/download-url`.
- **Index** (canonical JSON: sorted keys, no whitespace, `/` unescaped, base64 data):
  `{"archiveId","parts":[{"attachmentId","digest","index","size"}],"v":1}`.
- **Manifest** (same encoding; absent optionals omitted):
  `{"aci","archiveId","conversations":[{"id","kind","peerAci"?,"title"?}],"createdAt","deviceId","expiresAt",`
  `"media":[{"contentType","durationMs"?,"fileName"?,"messageId","part","position","size"}],"mediaCutoff",`
  `"messages":[{"body"?,"conversationId","direction","id","senderAci"?,"timestamp"}],"v":1}`; `kind` is
  `direct | group | noteToSelf`, `direction` `incoming | outgoing`. A direct conversation titled only by the
  device address-book name of the contact the user picked (MSGR-2.12-IOS, `peer_profiles.contact_name`) is exported
  with no `title` (the optional is omitted; the shape is unchanged) — the same rule, one shared helper
  (`ExportableTitle`), the linked initial-state snapshot applies.

## Integrity, expiry, retry, consumption

- **Integrity.** The importer checks a part's SHA-256 against the index (the index's against `indexDigest`) BEFORE
  decrypting: a mismatch is a transport failure (`digestMismatch`, nothing decrypted, re-download). A part whose
  digest matches but whose chunks do not verify is tampering (`authenticationFailed`): the import stops, nothing is
  applied.
- **Expiry.** `expiresAt = createdAt + 86 400 s`; the importer refuses an expired decision — at or after
  `expiresAt` on its own clock — before downloading or decrypting any part. The reference reader enforces it:
  `HistoryArchiveReader.index(_:archive:now:)` throws `expired` (pinned by `HistoryArchiveExpiryTests` and
  `LinkedHistoryTransferVectorTests`).
- **Retry / resume.** Each part upload is tried at most 3 times. An interrupted run resumes within the same approved
  session: complete parts are kept (the manifest frozen in part 0 is what the resume continues, so no entry is added
  or duplicated), partial `.sealing` files are deleted, and a part this session already uploaded is never uploaded
  again. The one-time key lives only in memory: a killed app abandons the session (a new transfer needs a new
  approval and a fresh key). Once the key is consumed `HistoryTransfer` deletes the session's work directory on every
  exit, so a relay failure after consumption (`deliveryFailed`) leaves no sealed part behind. The shell's `LiveHistoryTransfer` takes the link session once and makes ONE attempt:
  when that attempt fails it deletes the attempt's `outbox/history-<archiveId>` directory (no sealed part stays on
  the phone) and the decision is spent, so resuming is the `HistoryTransfer` API's behaviour within a session, not
  something the live screen offers after a failure.
- **Consumption.** The key is consumed when the decision envelope carrying it is sealed — only after every part
  (and the index) was uploaded. A second archive or envelope under a consumed key is refused (`keyConsumed`); the
  importer imports an `archiveId` at most once.

## Vectors

`contracts/schemas/linked-history-transfer-v1.json` → `vectors`:

- **keyExchange**: new-device private key `11…11`, ephemeral `22…22`, nonce `33…33`; the agreement
  `9e004098…f35056` (as in provisioning) derives `40e8c1ad195ed671dfe52766d2f45632c8f28ad57229b0ca1373e4d87198135e`
  under `msgr-history-transfer`; the transfer and Start fresh plaintexts and their sealed bytes.
- **archive**: archive key `44…44`; part keys 0, 1 and the index key; a manifest, its sealed part 0 and SHA-256; a
  3-byte media part 1; the index naming both and its sealed bytes and SHA-256.

## Consumer (iOS, MSGR-32.14-IOS)

The linked iPad is the new device of this contract. Everything below is what `MsgrProtocol`'s `HistoryImporter`,
`MsgrStorage`'s `HistoryImportStore` and the shell's `HistoryImportCoordinator` do; the pinned proofs are
`HistoryImporter*Tests`, `HistoryImportPrivacyTests`, `HistoryImportStoreTests`, `HistoryImportCoordinatorTests`,
`DeviceLinkModelHistoryTests`, `NewDeviceProvisionerHistoryKeyTests`, `LinkedHistoryImportUITests` and the receipts
`docs/evidence/msgr-32-14-ios/contract-receipts.json`; `scripts/history-import-red-proof.sh` writes the pre-fix red
proof (`docs/evidence/msgr-32-14-ios/red-proof.json`).

- **Hand-off of the link-session key and socket.** The decision is sealed to the SAME link-session public key the QR
  showed, so the iPad keeps that key after the provisioning envelope. `NewDeviceProvisioner.receiveRetainingHistoryKey`
  consumes the session exactly like `receive` (a provisioning replay is still `replayed`) and hands the private key
  over as a one-shot, memory-only `HistoryDecisionKey`: it can open only an HKDF `msgr-history-transfer` envelope
  (`HistoryTransferEnvelope.open` with this iPad's own binding — aci, device id, link code), never a provisioning one,
  and the first `open` drops it. `DeviceLinkModel` does NOT cancel the socket after the envelope when it has a
  hand-off sink: only after `PUT /devices/link` succeeded does it deliver the key, the still-open socket, the binding
  and the iPad's own link start, and then the shell installs the registration. A failed exchange or a stale session
  cancels the socket and discards the key.
- **Wait.** The coordinator starts waiting for the decision frame at once, racing a 15-minute timer (the desktop's
  `decisionWaitMs`). Outcomes stay distinct: `timedOut` (the phone's Cancel sends nothing, so this is how it looks),
  `stopped` (unlink, wipe, re-register), `closed` (the socket ended or the address timed out), `refused` (the frame is
  not a decision for this session, or the key was already used), `startFresh` and `finished(…)`. Every exit cancels the
  socket and discards the key.
- **Order.** A Transfer decision is held in memory (its archive key already moved into a wipeable
  `OneTimeArchiveKey`) until the initial state's completion marker exists; only then does the importer run. Start
  fresh ends there — the importer is never built, nothing is fetched or written. `HistoryImportStore` re-derives the
  ordering itself: without the `initial-state` row it writes nothing (`initialStateMissing`).
- **Reading the archive: expiry → digest → AEAD → document.** `now >= expiresAt` is `expired` with ZERO fetches. Then
  for each part its SHA-256 against the index (the index's against `indexDigest`) BEFORE any decrypt
  (`digestMismatch`: bytes arrived, nothing decrypted), then the part key's chunked AEAD (`decryptFailed`:
  tampering), then the document. The manifest must be this decision's (aci, device id, `expiresAt`, archive id), name
  only known conversations and messages and parts the index lists, with unique ids and enum values from the contract;
  an index or manifest above 16 MiB is refused. Any contradiction is `malformed`. A fetch failure is its own
  `downloadFailed`.
- **Media floor.** Media is kept only for messages at or after `max(manifest.mediaCutoff, linkStartedAt − 45 days −
  1 hour)`, where `linkStartedAt` is THIS iPad's own link-session start: an earlier phone cutoff cannot widen it. An
  out-of-window entry is dropped and its part is never downloaded; its text still imports.
- **No plaintext on disk.** Parts are downloaded as ciphertext files, each deleted on every exit. A kept media part goes
  through `EncryptedAttachmentStore.ingest` (digest first, then decrypt chunk by chunk, re-sealed straight into the
  store under a fresh per-file key): no plaintext file exists. The index and manifest are read into memory only.
  Nothing logs.
- **One transaction, marker last.** `HistoryImportStore.importHistory` writes every conversation mapping, message and
  attachment row and then the `history-import` row of `account_state_versions` (value: the archive id) in ONE
  transaction; any failure rolls everything back and the importer deletes the files it ingested. At most one import per
  installation: a later archive is `alreadyImported`. No new table or migration.
- **Conversation mapping.** Note to Self lands on the iPad's note-to-self conversation. A direct chat lands on the
  conversation with that peer, else a same-id direct row, else a NEW direct conversation that stays a message request
  until an imported outgoing message accepts it. A group lands on the same-id group conversation the initial state
  created; the manifest carries no group id or key, so a group the iPad has no conversation for is skipped with its
  messages and media (counted, never created). Imported messages never count as unread and never notify (incoming
  rows are stored `read`), and a message live delivery already stored (same conversation, timestamp, direction and, for
  incoming, sender) is skipped, not doubled.
- **Key wipe.** The importer owns the `OneTimeArchiveKey` — a buffer it allocates, overwrites with `memset_s` and frees —
  and wipes it on every exit. The decrypted decision JSON and `Plaintext.archive` are short-lived Swift values that
  cannot be guaranteed zeroed without changing the producer's types; the importer copies the key out immediately and
  drops them. This is the documented residual.

## Open items for the counterpart

- No dedicated relay route for history exists; the archive rides the attachment object store (its server-side
  retention, not `expiresAt`, decides when objects disappear) and the decision rides the provisioning socket, so the
  new device must keep its provisioning address open after linking until it receives a decision (or times out).
  Both are counterpart runtime behaviours this repo cannot prove.
- The live relay does not do that today: msgr-server's `src/provisioning/registry.ts` `deliver()` sends the FIRST
  envelope and then closes the socket with code 1000, and its doc says an address is good for exactly one relay. The
  phone's decision `PUT /provisioning/{address}` therefore finds no waiting socket, and a real iPad ends with the
  coordinator outcome `closed`: no history is imported and nothing breaks. Keeping the address open after
  provisioning (or a dedicated history route) is a msgr-server change, out of this repo; the iPad side is complete
  and proven here with scripted channels and the DEBUG stub only. msgr-desktop's MSGR-12.8-DESKTOP relies on the same
  assumption. The requirement is declared to msgr-server as the dependsOn `msgr-server-provisioning-history-relay-v1`
  in `contracts/msgr-32-14-ios.yaml` (a second envelope relayed on the same address, open for at least the 15-minute
  decision wait); no msgr-server ticket publishes it yet.
