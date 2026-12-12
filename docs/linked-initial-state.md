# Linked-device initial state (`msgr-linked-initial-state-v1`)

MSGR-7.4-IOS. The phone (the account's primary, device 1) is the ONLY producer of the state a newly linked device
(MSGR-12.7-DESKTOP, a tablet) imports once after provisioning (`docs/provisioning.md`): the phone-synced contacts and
contact-discovery matches, the groups this account is an authorized member of, the conversation-list metadata and the
account-synced settings. This file is the cross-client contract; the consumer implements against it and the retained
producer bytes, never against a guessed payload.

| Artifact | What it pins |
| --- | --- |
| `contracts/schemas/linked-initial-state-v1.json` | The closed JSON Schema of the document and of both transport documents. |
| `contracts/msgr-7-4-ios.yaml` | The blackboard record: `exposes: msgr-linked-initial-state-v1` (type `mock`), field + wire facts. |
| `Tests/Fixtures/linked-initial-state-vector.json` | Producer bytes: the canonical snapshot of a seeded store, its chunk document(s), the request, the filler. |
| `LinkedStateSnapshotVectorTests` | The fixture is byte-for-byte the production encoder's output; the schema accepts it and is closed. |
| `LinkedStateSnapshotFlowTests` / `…ConvergenceTests` / `…BuilderTests` | Authorization, encryption, chunking, convergence and exclusions over the production path. |
| `docs/evidence/msgr-7-4-ios/contract-gate/` | `contract_gate.py` receipts (green, breaking, boundary, could-not-run) on an isolated store copy, sha256-bound; the MSGR-12.7-DESKTOP consumer there is an **expectation fixture**, not live coverage. |

## Transport and encryption

1. The linked device sends `{"v":1,"kind":"snapshotRequest","timestamp":<ms>}` (docs/content-schema.md) to its OWN
   aci, device 1, in envelope type **`sync`**, through its LibSignalClient session with the phone (a
   PreKeySignalMessage or a SignalMessage; a receiver reads it as the former when it parses as one).
2. The phone answers with one or more `snapshotChunk` documents, each padded (160-byte buckets) and LibSignalClient-
   encrypted per device in its own `PUT /messages/{own aci}` batch, envelope type `sync`. The relay sees only ciphertext
   and routing metadata; no key that could open a chunk ever leaves the two devices' Signal sessions. Nothing new is
   encrypted with any other primitive.
3. The relay requires an own-aci batch to address EVERY other live device of the account (msgr-server `storeBatch`, 409
   otherwise). Only the requester's entry carries the chunk; every other device's entry is the padded filler
   `{"v":1}`, which every client reads as nothing (a `sync` carrying no `sentSync` is only recorded as processed).
4. A 409 / 410 earns exactly one retry after archiving the extra / stale sessions and re-reading `GET /devices`; a
   requester missing from the re-read list gets nothing more.

## Authorization (both halves required)

- **Receiver side (`EnvelopeProcessor`).** A `snapshotRequest` is honoured only inside a `sync` envelope, which is
  accepted only from the account's own aci (any other aci: refused before decrypting) and only when the sender's
  identity key equals this device's (the PreKeySignalMessage's before decrypting, the session's after). A
  `snapshotRequest` in any other envelope type is an Unsupported row. The request is recorded (guid only, no message
  row) in the decrypting transaction and handed to the producer after the commit.
- **Producer side (`LinkedStateSnapshotCoordinator`).** Only the primary (device 1) answers. At RESPONSE time it
  re-reads `GET /devices`; a requester not on that list (revoked, unlinked, or this device itself) and a list that
  cannot be read both get nothing. Sessions to own devices are installed only from bundles under this device's identity
  key, so a relay-made ghost device gets no session and nothing is sent to it.
- Failures are payload-free (`LinkedStateSnapshotCoordinator.Refusal`, `MessageSendFailure`); nothing in the path logs.

## The document

Canonical UTF-8 JSON exactly like every content document: keys sorted at every level, no whitespace, `/` not escaped,
absent optionals **omitted (never `null`)**, binary fields standard padded base64. `v` is always `1`.

```
{ "v": 1,
  "contacts":      [ { aci, numberHashes, profileKey?, username? } ],
  "groups":        [ { groupId, key, revision, name?, description, timerSeconds,
                       permissions: { addMembers, editInfo, pinMessages, sendMessages },
                       inviteLinkId?, inviteLinkApproval, members: [ { aci, role } ] } ],
  "conversations": [ { id, kind, recipientAci?, groupId?, title?, timerSeconds, pinned, blocked, requestState } ],
  "settings":      { readReceipts, typingIndicators, linkPreviews, defaultTimerSeconds,
                     numberVisibility, findByNumber, username? } }
```

| Field | Source on the phone | Notes |
| --- | --- | --- |
| `contacts[].aci` | `discovered_contacts` ∪ `peer_profiles` | Lowercase UUID; **merge key**; sorted ascending. |
| `contacts[].numberHashes` | `discovered_contacts.number_hash` | Base64 HMAC-SHA256 discovery hashes, sorted; `[]` when not discovered. Never a number. |
| `contacts[].profileKey` | `peer_profiles.profile_key` | 32 bytes; omitted when the peer shared none. |
| `contacts[].username` | `peer_profiles.username` | The validated username the phone used to reach the peer. |
| `groups[]` | `groups` + `group_members` | ONLY `membership = member`, server-confirmed, holding a key: never a placeholder an unverified sender seeded, a left group or a pending join. **Merge key** `groupId`; sorted. `key` is the 32-byte group key; `members` keep roster order, `role` ∈ `admin` \| `member` \| `pending`; permission values ∈ `admins` \| `members`. |
| `conversations[]` | `conversations` | Every conversation except a group one whose group is not in `groups`. **Merge key** `id` (the phone's id); sorted. `kind` ∈ `direct` \| `group` \| `noteToSelf`; `recipientAci` only for `direct`, `groupId` only for `group`; `timerSeconds` 0 = off; `requestState` ∈ `accepted` \| `pending`. |
| `settings` | `preferences` | Account-level only. `numberVisibility` ∈ `nobody` \| `myContacts` \| `everyone`; `findByNumber` ∈ `everyone` \| `nobody`; `username` omitted when none. |

### Exclusions (closed inventory)

The schema has NO field for, and the producer never reads into it: message history / any message archive, the
recovery key or any backup state, the identity key or any credential, the account's own profile key (provisioning
already carries it), per-device settings and appearance (app lock, screenshot blocking, call relaying, notification
previews, registration-lock state, theme), unread counts, drafts, folders, local-only display names and role labels,
peer profile names / avatars (the consumer fetches them with `profileKey`), and any address-book data. Desktop
address-book discovery stays MSGR-12.7-DESKTOP's own. A direct conversation whose title exists only as the address-book
name of the contact the user picked in Find contacts (MSGR-2.12-IOS, `peer_profiles.contact_name`) is exported with the
title ABSENT (`LinkedStateInventoryStore`); a title the profile name or username resolves to is exported unchanged.

## Chunks, ordering, completion, retry and replay

- The canonical snapshot bytes are cut into consecutive ranges of at most **32 768** bytes (`snapshotChunk.data`),
  index `0 … total-1` in byte order. `total` (1 – **1024**) is the bounded completion marker; a larger snapshot is not
  sent at all. 32 KiB keeps every envelope far under the relay's 256 KiB content cap.
- Every chunk of one response carries the same `snapshotId` (lowercase UUID) and `timestamp` (the response time, ms).
  Every response — including the answer to a re-request — gets a FRESH `snapshotId`.
- Consumer algorithm (implemented in production by `Sources/MsgrProtocol/LinkedStateReassembly.swift`, MSGR-32.13-IOS;
  `Tests/MsgrProtocolTests/LinkedStateReassembler.swift` stays the independent test-side copy the 7.4 producer proofs
  use):
  1. Ignore a chunk of a response already completed or superseded (replay-safe).
  2. Order responses by (`timestamp`, `snapshotId`): a chunk of a NEWER response drops the older partial one; a chunk
     of an older response is ignored, also after the newer one completed (nothing at or below the newest completed
     response is assembled).
  3. Ignore a chunk whose `total` differs from its response's first chunk, and a repeated `index`.
  4. The response completes exactly when indices `0 … total-1` are all present: concatenate in index order, decode.
     Bytes that are not a v1 document with unique merge keys apply NOTHING.
  5. Import by merge key (a later snapshot's row replaces the earlier one), so a replayed or repeated snapshot never
     duplicates a contact, group or conversation.
- Failure classes are distinct: a chunk that never arrives leaves the response incomplete forever (the consumer
  re-requests; nothing was recorded for it); a chunk whose ciphertext was tampered with fails Signal decryption, is
  recorded as processed and acked, and likewise never completes the response. Neither partially applies.
- The phone stops a response at its first chunk that cannot be sent; the requester re-requests.
- The phone sends a response on its own task, outside its delivery gate, so the request is acked and other envelopes
  keep flowing while the chunks go out. It runs at most ONE response per requesting device: a re-request that
  arrives while that device's response is still being sent is dropped (`Refusal.alreadyResponding`), and the
  running response is the answer. A consumer whose response did not complete re-requests once it stops receiving
  chunks.

## Consumer (MSGR-32.13-IOS, the linked iPad)

An iPad is always a linked device (device id >= 2); it is the consumer, the phone the producer. Nothing here changes
the producer's bytes.

- **Request.** When the shell installs a linked registration, `InitialSyncModel.resume()` reads the store's completion
  marker and, while it is absent, sends ONE `snapshotRequest` (`MessageSender.sendSnapshotRequest`): the padded
  document in a single own-aci `sync` batch addressed to device 1, the padded `{"v":1}` filler to every other own
  device the relay names. A linked device cannot `GET /devices` (primary only), so the other devices are learned from
  the relay's one 409 (`missingDevices` added, `extraDevices` dropped), with exactly one corrected retry (a 410 archives
  the stale sessions and retries once too). A relay that no longer lists device 1 ends with `.noDevices`.
- **Primary-only.** `EnvelopeProcessor` hands a `snapshotChunk` to `snapshotChunkHandler` ONLY from an own-aci,
  own-identity `sync` envelope whose relay-stamped source device is 1, on a device that is not 1. Any other source
  (another linked device), the phone itself, or a non-`sync` envelope records the chunk only (an Unsupported row for a
  non-`sync` one). The shell installs the importer only for a credential with device id >= 2.
- **Import.** `LinkedStateReassembly` (the algorithm above, in memory, never a file) -> `LinkedInitialStateDecoder`
  (strict against `contracts/schemas/linked-initial-state-v1.json`: a closed key set at every level, no `null`, enums,
  `v` 1, lowercase-UUID acis, 32-byte keys, non-negative timers, kind-consistent conversations, unique merge keys; a
  refusal is payload-free) -> `LinkedStateImportStore.importInitialState`, ONE write transaction:
  - contacts: discovery hashes by hash, the profile key (so the name and avatar are fetched later with it) and the
    username;
  - groups: saved confirmed and with their keys; a placeholder an earlier envelope seeded is upgraded in place;
  - conversations merge by id; a direct one first onto the existing conversation with that `recipient_aci`; Note to
    Self onto `note-to-self`; pinned, blocked, timer and request state are written; a title absent from the snapshot
    stays absent and never replaces a known one;
  - settings: the four account-wide privacy toggles through the MSGR-7.5-IOS last-writer-wins version (`privacy`,
    stamped with the snapshot's `timestamp`, so a newer account-state change already received is kept and this device
    never echoes them back); the number visibility, "find by number" (stored as already confirmed, so no
    `PUT /accounts/discoverability` follows) and the username. App lock, Block screenshots, message previews, in-app
    sounds and every other per-device setting are never touched;
  - the completion marker (`account_state_versions` key `initial-state`, value the `snapshotId`) in the same
    transaction. Any failure rolls back everything, marker included.
- **Failure classes** stay distinct: a chunk that never arrives leaves the response incomplete and writes nothing
  (the request timer re-asks); a tampered ciphertext fails Signal decryption, is recorded and acked, and the importer
  never sees it; a complete response that does not decode is refused (`InitialStateProgress.rejected`), applies
  nothing and writes no marker.
- **Overlay and retry.** "Syncing with your phone" covers the whole adaptive root (the split view included) from the
  first frame of a device without the marker until the importer publishes `.completed`; the request, partial
  responses and a refused response never dismiss it. While the store is still being read (before it is known whether
  the marker exists) a blank, content-free cover of the same fill hides the root (`initial-sync-checking`), and is
  gone at once for a device that already imported. A refused response sends the "Received N of M parts" line back to
  "Waiting for your phone" (its parts are gone); nothing else changes. With no chunk for 60 s the request is sent again, the delay
  doubling to a 1 h cap, at most 8 unanswered expiries (a chunk resets both; msgr-desktop's `src/main/sync.ts` does the
  same). Backgrounding or re-registering stops the timer and sends nothing; the next foreground re-arms it for what
  is left of the current delay since the last request or chunk, keeping the backoff (it never re-sends at once), unless
  the marker exists. After the 8th unanswered expiry the overlay stays up but says the phone has not answered and
  offers Try again (`initial-sync-retry`, `InitialSyncModel.retry()`: a fresh cycle); a chunk also clears that state.
  With the phone offline the overlay therefore stays up, by design.
- **Pinned by** LinkedInitialStateDecoderTests, LinkedStateImporterOrderTests, LinkedStateImportStoreTests,
  LinkedStateImportFlowTests, MessageSenderSnapshotRequestTests, LinkedStateImportPrivacyTests, InitialSyncModelTests,
  InitialSyncHostRenderTests (what the host draws over the root in each state, measured as pixels),
  InitialSyncWiringTests, InitialSyncPresenterTests, UITestInitialSyncTests, IPadInitialSyncUITests and
  LinkedStateContractReceiptsTests (contracts/msgr-32-4-ios.yaml, `scripts/linked_state_contract_receipts.py`);
  `scripts/initial-sync-red-proof.sh` writes the pre-fix red proof (docs/evidence/msgr-32-13-ios/red-proof.json).

## Vectors

`Tests/Fixtures/linked-initial-state-vector.json` holds the producer bytes of a fixed seed (`ownAci`
`0a0a0a0a-0a0a-4a0a-8a0a-0a0a0a0a0a0a`, `snapshotId` `5b1e2c3d-4f5a-4b6c-8d7e-9f0a1b2c3d4e`, `timestamp`
`1800000900000`): `snapshot` (1 735 bytes), its single `chunks[0]` document (padded to 2 560 bytes), `request` and
`filler`, plus the list of seeded-but-excluded state. The two transport kinds' minimal vectors are in
`docs/content-schema.md`.

## Scope of the proof

The producer proof runs on a macOS host under `swift test` with a controlled linked protocol peer (a second device
identity of the same account with real LibSignalClient sessions) over stubbed relay routes: no physical phone, no
desktop UI. Device release certification of this path is NOT executed here and remains incomplete.
