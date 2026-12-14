# Linked-device account state (`msgr-linked-account-state-v1`, MSGR-7.5-IOS)

The bidirectional, end-to-end-encrypted sync of ACCOUNT-wide state between this account's devices — the phone and
every linked device (MSGR-12.11-DESKTOP is the first consumer). It extends the MSGR-7.3-IOS own-device fan-out
(`sentSync`, docs/content-schema.md) without changing a byte of it. MSGR-7.4-IOS's initial snapshot
(docs/linked-initial-state.md) seeds a new device; this contract keeps it current afterwards.

Contract record: `contracts/msgr-7-5-ios.yaml` (mock checker: field / wire facts only). Schema:
`contracts/schemas/linked-account-state-v1.json`. Producer bytes: `Tests/Fixtures/linked-account-state-vectors.json`,
pinned by `AccountStateSyncVectorTests`.

## Transport

Every document is the canonical v1 content-document JSON (sorted keys except the ticket-ordered `nicknameSync`
described below, no whitespace, `/` unescaped), zero-padded to
the next 160-byte multiple and encrypted per device with LibSignalClient — the MSGR-7.3-IOS own-device fan-out
(`MessageSender.submitSync`): one `PUT /messages/{own aci}` with every entry typed `sync`, the `GET /devices` cache
and refresh, exactly one 409 / 410 retry, and a ghost device (an own-aci bundle under any other identity key) gets no
session and no copy. The relay sees only ciphertext and routing metadata.

A receiver honours these documents ONLY inside an envelope of type `sync` from its own aci whose sender identity key
equals its own (checked before decrypting a PreKeySignalMessage, against the session's identity after a SignalMessage):

- a `sync` envelope from any other aci is `unsupportedEnvelopeType` before decrypting (poison, acked);
- a `sync` from a revoked / ghost device (own aci, other identity key) is only recorded (guid) and acked;
- the same documents in a `prekey` / `ciphertext` envelope — from anyone, the own devices included — are an
  Unsupported row, never applied.

## The closed event inventory

| State | Document | Applied on the receiver |
|---|---|---|
| Sent-message copies | `sentSync` + nested `text` (MSGR-7.3-IOS, unchanged) | outgoing `sent` row in the chat with `destinationAci` |
| Reactions | `sentSync` + nested `reaction` | this account's reaction to the target (own message: author = own aci) |
| Edits | `sentSync` + nested `edit` | this account's own text at `targetTimestamp`, within 24 h of it |
| Pins | `sentSync` + nested `pin` | pin / unpin (at most 3 per chat) |
| Disappearing timers | `sentSync` + nested `timerUpdate` | the chat's timer; `expireTimerSeconds: 0` is an explicit STOP |
| Screenshot requirement (MSGR-33.10-IOS) | `sentSync` + nested `screenshotPolicy` | this account's own requirement of `destinationAci`'s chat (newest `timestamp` wins; only that direction — the peer's requirement is untouched); no row, no unread, no notification |
| Delivered / read state | `readSync` (`type`: `delivery` \| `read`) | incoming rows of `targetAuthorAci` at `timestamps` move forward; a read starts the countdown and recounts unread |
| Account-scoped message deletion | `deleteSync` | the message (`targetAuthorAci`, `targetTimestamp`) and its reactions / edits / pin / files |
| Blocks | `blockSync` | the peer's block flag (sent only after the server's 2xx) |
| Folder name / order / membership | `folderSync` | the whole folder list: ids, names, order (array order), members |
| Privacy toggles | `privacySync` | read receipts, typing indicators, link previews, default timer |
| Private contact nicknames (MSGR-18.5-IOS) | `nicknameSync` | the nickname of `peerAci` (`""` removes it); the chat is retitled |

Never an event: a local-only conversation deletion (Report's wipe of the conversation's messages — only its
server-held block travels), per-device appearance and security settings (App lock, Block screenshots, Always relay
calls), a message EXPIRING (every device runs its own countdown), drafts, unread counters, a recovery key, backup state
or any credential. The inventory has no kind that could express them.

### Wire shapes

Every field is required, none is nullable; acis are lowercase UUIDs; timestamps are ms-epoch integers.

```json
{"kind":"readSync","targetAuthorAci":"<aci>","timestamp":<ms>,"timestamps":[<ms>],"type":"delivery|read","v":1}
{"kind":"deleteSync","targetAuthorAci":"<aci>","targetTimestamp":<ms>,"timestamp":<ms>,"v":1}
{"blocked":<bool>,"kind":"blockSync","peerAci":"<aci>","timestamp":<ms>,"v":1}
{"folders":[{"id":"<uuid>","memberAcis":["<aci>"],"memberGroupIds":["<group id>"],"name":"<name>"}],"kind":"folderSync","timestamp":<ms>,"v":1}
{"defaultTimerSeconds":<n>,"kind":"privacySync","linkPreviews":<bool>,"readReceipts":<bool>,"timestamp":<ms>,"typingIndicators":<bool>,"v":1}
{"v":1,"kind":"nicknameSync","timestamp":<ms>,"peerAci":"<aci>","nickname":"<string>"}
```

#### `nicknameSync` (MSGR-18.5-IOS, `msgr-nickname-sync-v1`, `contracts/msgr-18-5-ios.yaml`)

The private nickname this account gave a contact, so it shows on every own device. It differs from the other kinds in
three deliberate ways, each fixed by its ticket:

- **Key order.** It is the ONE document not written with sorted keys: the keys are exactly `v, kind, timestamp,
  peerAci, nickname` (`ContentDocument+Nickname.swift`'s dedicated writer; values escaped by the same encoder, `/`
  unescaped, no whitespace). Decoding still accepts any key order. Vectors (byte-exact, in
  `Tests/Fixtures/linked-account-state-vectors.json`, pinned by `AccountStateSyncVectorTests` and
  `NicknameSyncCodecTests`):
  - set: `{"v":1,"kind":"nicknameSync","timestamp":1767225600000,"peerAci":"0f8c2a4e-6b1d-4f3a-9c7e-2d5b8a1e4f60","nickname":"Mars"}`
  - remove: `{"v":1,"kind":"nicknameSync","timestamp":1767225660000,"peerAci":"0f8c2a4e-6b1d-4f3a-9c7e-2d5b8a1e4f60","nickname":""}`
- **Values.** `nickname` is `""` for a removal, otherwise 1–32 user-perceived characters (grapheme clusters) after
  trimming leading and trailing whitespace; a blank or longer value, a non-lowercase-UUID `peerAci`, or any missing,
  mistyped or `null` field makes the document Unsupported.
- **Ordering.** Per `peerAci`, a change applies only when its `timestamp` is STRICTLY newer than the stored change's
  (`peer_profiles.nickname_updated_at`, v20 — kept on removal too); an equal or older one is ignored whatever its value.
  There is no equal-timestamp value tie-break (unlike the other state keys). A local change is stamped strictly newer
  than the stored one, queued once in `account_state_outbox` (kind `'nickname'`) and sent by `AccountStatePublisher`;
  an applied change is never queued. When a newer incoming change supersedes an unsent local change, its pending
  outbox entry is removed in the same transaction, so reading the current nickname cannot echo the incoming value.
  Equal or older incoming changes leave the newer local publication intact, and other peers' publications stay queued.
  `PeerProfileNicknameTests` and `NicknameSyncDeliveryTests` cover this offline overlap.

A nickname is never sent to the peer or to the relay in plaintext, never logged, and never exported: the initial-state
snapshot, history transfer and secure-backup archive carry the title the profile name / username resolves to instead
(`ExportableTitle`). `NicknameExportTests` exercises all three production adapters and the exported group roster;
the local group member presentation reads the shared resolver without changing that roster.

The `sentSync` shapes are docs/content-schema.md's, with the nested document being the exact one sent to the peer. A
`folderSync` is refused whole when a folder id is not a lowercase UUID or repeats, or a name is blank, untrimmed or
repeats case-insensitively. Anything else malformed decodes to Unsupported.

## Ordering, idempotence and catch-up

- **Last-writer-wins per state key** — reaction (per message), pin (per message), timer (per chat), block (per peer),
  folders (the whole list), privacy (the whole set): a change applies only when its `timestamp` is larger than the
  stored one for the key, or equal and its canonical value sorts later by UTF-8 bytes. The values: a reaction's emoji
  (`""` when removed), a pin `"1"` / `"0"`, a timer its decimal seconds, a block `"1"` / `"0"`, folders / privacy the
  canonical JSON of the list / set (folder members sorted). Local changes stamp the same store
  (`account_state_versions`, v16), so an older synced change never undoes a newer local one.
- **Edits** apply only when newer than the message's last edit; **read / delivered** only move a row forward;
  a **delete** removes once. A deleted message takes its `reaction:` / `pin:` versions with it (pruned in the
  deleting transaction; a later replay naming it finds no message and is only recorded).
- **Ambiguous own target**: `deleteSync` names this account's own message by `targetTimestamp` alone; when the
  receiver holds two or more own texts at that millisecond (different chats) it cannot tell which one was meant, so it
  deletes none and only records the change — the missing-target rule below.
- **Idempotence**: the envelope guid (`processed_envelopes`, in the apply's one transaction) makes a redelivery a
  no-op; a replayed document under a new guid is a no-op by the rules above (a sent-message copy already held at its
  timestamp is only recorded).
- **Missing targets**: a change naming a message or chat the receiver does not hold is recorded without inventing
  state (a block of a peer without a chat mirrors the server like the launch reconcile: a hidden, blocked request).
- **Offline catch-up**: a receiver drains its queue through `DeliveryCoordinator` (FIFO, ack after commit); a producer
  never loses a change made while offline — `account_state_outbox` (v16) keeps Delete for me / folder / privacy
  publications until `AccountStatePublisher` has sent them.
- **Proof matrix** (production transport, every named kind, both directions): phone → peer in
  `AccountStateSyncRoundTripTests` (same-guid duplicates) and `AccountStateSyncMatrixTests` (replays under a new
  guid, older conflicting changes arriving before and after, and an offline drain with all of them mixed in); peer →
  phone in `AccountStateSyncPeerToPhoneTests` (duplicates, replays, older changes) and
  `AccountStateSyncPeerMatrixTests` (the offline drain, and the phone's own concurrent change to every
  last-writer-wins kind against an earlier and a later one from the peer). Both directions share the inventory in
  `Tests/MsgrProtocolTests/AccountStateRows.swift`.

## Producers on the phone

| Change | Production path |
|---|---|
| Sent-message copy, reaction, edit, pin, timer | `MessageSender.sendText` / `sendReaction` / `sendEdit` / `sendPin` / `sendTimerUpdate` → `syncSent` |
| Read | `ReadReceiptCoordinator.conversationViewed` → `readSync` (Read receipts on or off) |
| Delivered | `MessageSender.sendHeldDeliveryReceipts` (Accept) → `readSync` type `delivery` |
| Block / unblock / Report's block | `ConversationRequestActions` → `blockSync` |
| Delete for me, folders, privacy toggles | the local store (`MessageStore.deleteForMe`, `ConversationStore` folder writes, `PreferencesStore.write`) → `AccountStateStore` → `AccountStatePublisher` (started by the shell's delivery build) |

No sync ever fails the local change it follows. Nothing in any of these paths logs.

## Consumer and producer (iOS linked iPad, MSGR-32.4-IOS)

A linked iPad (device id >= 2) is both ends of this contract: it applies the phone's changes and sends its own, through
the same production paths as the phone.

**Consumer.** An own-aci `sync` envelope from the phone is decrypted by the iPad's `EnvelopeProcessor` and applied by
`MessageStore.apply` exactly as on the phone (`EnvelopeProcessor+AccountState`, `MessageStore+AccountState`), so a
sent-message change appears in the iPad's conversation as sent BY ME (live, on the conversation's snapshot stream) and
a later edit changes that same message. Inbound apply is deliberately **not** gated on initial sync: it runs from
delivery start under last-writer-wins, and the initial-state import (docs/linked-initial-state.md) merges through the
same version store, so a change that arrives first is never undone by an older snapshot and one that arrives later wins.

**Producer: targets.** `MessageSender.otherOwnDevices` used to return `[]` on any device id >= 2, so a linked iPad sent
nothing at all and `AccountStatePublisher` dropped its queued deletions / folders / privacy / nickname rows as
"no other device". A linked device now starts from the cached learned list, else the primary (device 1) alone, and
**never** calls `GET /v1/devices` (primary only). It learns the rest from the ONE 409 the relay answers an own-aci batch
with, like `sendSnapshotRequest`: `missingDevices` are added, `extraDevices` dropped (their sessions archived) and its
own id removed; a 410 archives the stale sessions and keeps the targets. The learned list is kept for later sends and
the retry still happens exactly once (`MessageSender+LinkedSync`). The phone's path is unchanged.

**Producer: start gate.** The iPad's `AccountStatePublisher` is started by the shell's `AccountStateChannel` only once
initial sync has completed — the completion marker `LinkedStateImporter` writes in the import's own transaction, or the
first `.completed` of the process progress feed — so a folder list or privacy toggle the iPad has not received yet is
never published over the phone's real state. The channel subscribes to the feed BEFORE reading the marker (the marker is
written before `.completed` is announced, so no completion is lost); the phone starts at once. The start task is
cancelled with the delivery stack (`DeliveryModel.signOut`).

**Proof.** `LinkedSyncTargetsTests` (targets, the 409 / 410 retry, no `GET /devices`), `LinkedAccountStateConsumerTests`
(every vector, in file order, phone -> iPad), `LinkedAccountStateProducerTests` (every category, iPad -> phone, outbox
kept until the 2xx), `LinkedAccountStateLeakTests` (ciphertext on the wire and at rest, no content in the logs),
`AccountStateChannelTests` / `LinkedAccountStateWiringTests` (the start gate and its wiring), `LinkedConversationLiveUpdateTests`,
`LinkedAccountStateUITests` (both idioms), `LinkedAccountStateContractReceiptsTests` and
`scripts/account-state-red-proof.sh` (docs/evidence/msgr-32-4-ios). A message expiring on the iPad is never an event
(`testAMessageExpiringOnTheIPadIsNeverAnEvent`); an explicit timer stop is.

## Vectors

`Tests/Fixtures/linked-account-state-vectors.json` holds one canonical document of every kind (own aci
`0a1b2c3d-4e5f-4a6b-8c7d-9e0f1a2b3c4d`, peer `6f1c2b9e-8d3a-4c57-9e21-0a4b5c6d7e8f`) and an equal-timestamp
reaction conflict whose documented winner (`👍` over `🎉`, by UTF-8 bytes) every implementation must reproduce.
