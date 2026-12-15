# Content document schema (v1)

The plaintext every msgr client encrypts with LibSignalClient for one 1:1 message, receipt, typing indicator,
disappearing-message timer change, attachment message, reaction, edit, pin, group key / sender-key hand-off or
own-device sent copy, and for one group message (MSGR-4.6-IOS; timers MSGR-5.3-IOS; attachments MSGR-5.5-IOS;
reactions, edits and pins MSGR-5.7-IOS; groups MSGR-6.3-IOS; `sentSync` MSGR-7.3-IOS). MSGR-3.6-ANDROID must produce
**the same bytes** for the same document; the vectors below are pinned on iOS by
`Tests/MsgrProtocolTests/ContentDocumentVectorTests.swift`, which reads this file.

## Shapes

`timestamp` values are milliseconds since the Unix epoch (64-bit integers). Acis are lowercase UUID strings.

MSGR-18.5-IOS adds the own-account `nicknameSync` document described in [linked-account-state.md](linked-account-state.md).
Its keys are written in the ticket's exact order `v, kind, timestamp, peerAci, nickname`, the single exception to
sorted-key encoding. It travels only as an own-account `sync`, never as a peer message or nested sent-message copy.
Its byte-exact set/removal vectors live in `Tests/Fixtures/linked-account-state-vectors.json`; every existing vector
in this document keeps its bytes.

| `kind` | Fields | Meaning |
| --- | --- | --- |
| `text` | `v`, `kind`, `timestamp`, `body`, optional `quote` = `{timestamp, authorAci, text}`, optional `profileKey`, optional `expireTimerSeconds`, optional `linkPreview` (MSGR-5.13-IOS, see "Link previews"), optional `storyContext` = `{authorAci, timestamp}` (MSGR-23.6-IOS, see "Story replies and reactions") | A text message. `timestamp` is the message's identity: receipts name it, and it equals the `PUT /messages` batch timestamp. `quote` (absent when the text quotes nothing) names the quoted message by its timestamp and author aci and repeats its text. `profileKey` (MSGR-2.9-IOS, absent when the sender shares none) is the sender's 32-byte profile key as standard padded base64 (44 characters); it opens the sender's encrypted profile (`docs/profile-cipher.md`). `expireTimerSeconds` (MSGR-5.3-IOS; absent when the sender's chat has no disappearing-message timer) is the sender's timer in seconds: the receiver's copy expires that long after it is read, even if its own copy of the setting lags. A negative value makes the document Unsupported. Optional `blockScreenshotters` (MSGR-33.10-IOS, see "Screenshot policy") is written only when `true`. |
| `receipt` | `v`, `kind`, `type` = `"delivery"` \| `"read"`, `timestamps` | The sender's messages with these `timestamp`s were delivered to (or read on) the device that sends the receipt. One read receipt lists every unread timestamp. |
| `timerUpdate` | `v`, `kind`, `timestamp`, `expireTimerSeconds` | MSGR-5.3-IOS: the sender changed the chat's disappearing-message timer to `expireTimerSeconds` seconds (`0` = off; the Timer screen offers 30, 300, 3600, 28800, 86400, 604800, 2419200 or a custom 1 – 2419200). The receiver stores it on the conversation and shows "<Name> set disappearing messages to <label>" (or "<Name> turned off disappearing messages"). A missing or negative `expireTimerSeconds` makes it Unsupported. |
| `typing` | `v`, `kind`, `action` = `"started"` \| `"stopped"`, `timestamp`, optional `groupId` | The sender started or stopped typing. `started` is sent at most every 10 s while the composer changes; `stopped` on send or after 5 s idle. A receiver shows `started` for 15 s, then clears it. `groupId` (MSGR-22.4-IOS) names the group the sender types in; see "Typing in a group". |
| `reaction` | `v`, `kind`, `timestamp`, `targetTimestamp`, `targetAuthorAci`, `emoji`, `remove`, optional `story` (MSGR-23.6-IOS, see "Story replies and reactions") | The sender reacted with `emoji` (non-empty) to the message whose content `timestamp` is `targetTimestamp` and whose author is `targetAuthorAci`. One reaction per sender per message: a new one replaces the sender's previous one; `remove: true` clears it. `timestamp` is the reaction's own send time. |
| `edit` | `v`, `kind`, `timestamp`, `targetTimestamp`, `body` | The sender replaced the body of ITS OWN message at `targetTimestamp` with `body`. A receiver accepts it only from that message's author and only when `timestamp` is no more than 24 h (86 400 000 ms) after `targetTimestamp`; anything else is dropped and shown as a "dropped content" system row. The previous body is kept locally for the Edited history. |
| `pin` | `v`, `kind`, `timestamp`, `targetTimestamp`, `targetAuthorAci`, `unpin` | The sender pinned (`unpin: false`) or unpinned (`unpin: true`) the message (`targetTimestamp`, `targetAuthorAci`) for both sides of the 1:1 chat. At most 3 messages are pinned per chat: a fourth pin releases the oldest. |
| `groupKey` | `v`, `kind`, `groupId`, `key`, `revision` | MSGR-6.3-IOS, always sent **1:1** (never in a group fan-out): the group key of `groupId` (the server's lowercase UUID) at server `revision`. `key` is the 32-byte key, standard base64 with padding. A creator or admin sends it to each member device when the member is added or approved, and a new one to every remaining member whenever an active member is removed (the state is re-sealed under it in the same `PATCH`). A receiver stores it when it does not know the group yet or the sender is an active member and `revision` is not older than its own; a different key forgets every sender key of the group. A key that is not 32 bytes, a negative `revision` or an empty `groupId` makes it Unsupported. |
| `senderKeyDistribution` | `v`, `kind`, `groupId`, `distributionMessage` | MSGR-6.3-IOS, always sent **1:1**: the sender's LibSignalClient `SenderKeyDistributionMessage` (`serialize()`, standard base64) for distribution id = `groupId`. Sent to every member before the sender's first group message and again after every key rotation. A receiver processes it into its sender-key store (`processSenderKeyDistributionMessage`); one whose distribution id is not `groupId` is Unsupported. |
| `attachment` | `v`, `kind`, `timestamp`, `attachments` (a non-empty array of files, below), optional `body`, optional `expireTimerSeconds`, optional `groupId` (MSGR-6.12-IOS, see "Group messages") | Files sent as one message (MSGR-5.5-IOS / MSGR-5.4-ANDROID), with an optional caption in `body`. `timestamp` is the message's identity, exactly as for `text`: receipts name it. `expireTimerSeconds` is the sender's disappearing-message timer exactly as for `text` (absent without one, so an untimed attachment keeps its bytes): the sender's copy expires that long after send, the receiver's that long after it is read, and the stored files go with the row. A negative value makes the document Unsupported. |
| `call` | `v`, `kind`, `callId`, `type` = `"offer"` \| `"answer"` \| `"ice"` \| `"hangup"` \| `"busy"`, `video`, optional `sdp`, optional `candidates` = `[{candidate, sdpMLineIndex, sdpMid}]`, optional `reason` | MSGR-8.3-IOS / MSGR-8.2-ANDROID call signaling (see "Calls" below). `callId` is a lowercase UUID that correlates every step of one call. `offer` / `answer` carry a non-empty `sdp` (the full session description, its DTLS fingerprint included) and no `candidates`; `ice` carries one or more trickled `candidates` and no `sdp`; `hangup` / `busy` carry neither. `reason` is written only on a `hangup` that is not a plain hang-up (`"timeout"`). `video` is always written. Anything else is Unsupported. |
| `sentSync` | `v`, `kind`, `destinationAci`, `timestamp`, `content` = the original document as a nested object; for a GROUP copy `groupId` in place of `destinationAci` (MSGR-6.19-IOS, see "Group sent sync") | MSGR-7.3-IOS (MSGR-7.2-ANDROID writes the same): this account's own copy of a document it sent to `destinationAci`, for its OTHER devices, so a linked desktop or tablet shows what the phone sent. The nested `content` is canonical like any document (its keys sorted too) and may be any kind except `sentSync`; an unreadable one makes the whole document Unsupported. iOS sends one for every text, to the account's own aci in envelope type `sync` (the ciphertext is a PreKeySignalMessage or a SignalMessage; a receiver reads it as the former when it parses as one). A receiver applies it ONLY when the envelope's source is its own aci, storing the wrapped text as an outgoing (sent) message to `destinationAci`; from any other aci it is never applied as the account's own. |
| `screenshotPolicy` | `v`, `kind`, `timestamp`, `blockScreenshotters` | MSGR-33.10-IOS (the contract of MSGR-33.9-ANDROID / 33.11-DESKTOP, see "Screenshot policy"): the sender's requirement that the other person's devices block screenshots in this 1:1 chat (`true`), or its withdrawal (`false`). Never a notification; a document that changes the stored requirement adds one system row (MSGR-33.17-IOS, "Requirement rows"). A missing `timestamp` or a `blockScreenshotters` that is not a JSON boolean makes it Unsupported. |
| `screenshotLock` | `v`, `kind`, `timestamp`, `locked` | MSGR-33.16-IOS (the contract of MSGR-33.9-ANDROID / 33.11-DESKTOP, see "Lock feedback"): whether the sender's device cannot read this 1:1 chat right now (`locked: true`, the other side's requirement applies while its Block screenshots is off) or can (`false`). Sent 1:1 to the peer's devices only; never a notification, row or unread count. A missing `timestamp` or a `locked` that is not a JSON boolean makes it Unsupported. |
| `snapshotRequest` | `v`, `kind`, `timestamp` | MSGR-7.4-IOS: a linked device of this account asks the primary (device 1) for the initial linked-device state. Honoured ONLY inside an envelope of type `sync` from the account's own aci whose sender identity key is the account's; anywhere else it is Unsupported. See `docs/linked-initial-state.md`. |
| `snapshotChunk` | `v`, `kind`, `timestamp`, `snapshotId`, `index`, `total`, `data` | MSGR-7.4-IOS: one consecutive byte range (`data`, standard base64, 1 – 32768 bytes) of the canonical `msgr-linked-initial-state-v1` document, sent by the primary in envelope type `sync` to the requesting device only. `snapshotId` is a lowercase UUID naming one response; `index` is 0-based and `total` (1 – 1024) is the bounded completion marker. Anything out of range is Unsupported. See `docs/linked-initial-state.md`. |
| `readSync`, `deleteSync`, `blockSync`, `folderSync`, `privacySync` | see `docs/linked-account-state.md` | MSGR-7.5-IOS (`msgr-linked-account-state-v1`): the linked-device account-state changes (delivered / read state, account-scoped deletion, blocks, folders, privacy toggles). Honoured ONLY inside an envelope of type `sync` from the account's own aci whose sender identity key is the account's; anywhere else they are Unsupported. MSGR-7.5-IOS also APPLIES a `sentSync` whose nested document is a `reaction`, `edit`, `pin` or `timerUpdate` as this account's own change; the `sentSync` bytes are unchanged. |

`v` is always `1`. `remove` and `unpin` are always written; a reader treats an absent one as `false`. A reaction or pin
names a message by (`targetTimestamp`, `targetAuthorAci`): in a 1:1 chat the author is either the sender of the
reaction / pin (the peer) or the receiver itself.

### Story replies and reactions (MSGR-23.6-IOS)

Two optional fields, on existing kinds (a client that predates them still reads the text / reaction), sorted like
every other key. iOS is their single send-side owner; the `story-reply` and `story-reaction` vectors below are the
producer bytes the Android and desktop repos copy byte for byte.

- `text.storyContext` = `{"authorAci":"…","timestamp":<ms>}`, absent unless the text replies to a story: the story's
  author (a lowercase UUID) and its content timestamp. A present `storyContext` that is not that object, or whose
  `authorAci` is not a UUID, makes the text Unsupported.
- `reaction.story` = `true`, written only when true (every message reaction keeps its bytes; absent reads `false`):
  the reaction's `targetTimestamp` / `targetAuthorAci` name a story instead of a message. A mistyped `story` makes the
  reaction Unsupported.

A reply or reaction is private to the author: the viewer sends exactly ONE 1:1 envelope to the author's aci — for a
group story too, never the group's sender-key path — and only on an explicit Send or React; viewing sends nothing. A
receiver keeps `storyContext` / `story` only when they name the receiver itself as the author: the reply shows
"Your story · <first line | Photo | Video>" ("Story no longer available" once the story expired) and the reaction a
"<Name> reacted <emoji> to your story" row; the sender's own copies read "Story · <excerpt>" and "You reacted <emoji>
to <Name>'s story". Anything naming another author is kept as a plain text / message reaction.

### Profile keys (MSGR-2.9-IOS)

- `profileKey` is an optional **field** of `text`, not a new kind: a client that predates it ignores the unknown field
  and still shows the text, whereas a new kind would reach it as an "Unsupported message" row.
- A sender attaches its key to **every outgoing text**, so a conversation that predates profiles learns the key with
  its next text. It is **never** attached to `receipt` or `typing` documents: delivery receipts go automatically to
  anyone who messages the account (message requests included), so sharing the key there would hand the profile to
  strangers.
- A receiver accepts only standard base64 of exactly 32 bytes. Anything else — not a string, not base64, another
  length — is ignored and the text is still stored with no key learned; a malformed key never costs the message.

### Link previews (MSGR-5.13-IOS; mirrored by MSGR-5.12-ANDROID)

- `linkPreview` is an optional **field** of `text`, not a new kind: `{"url":"https://…","title":"…","description":"…",
  "image":{<attachment file>}}`. `url` is required; `title`, `description` and `image` are optional and **omitted**
  when absent (never `null`). Keys sort like every other object (`description`, `image`, `title`, `url`). A client
  that predates it ignores the unknown field and shows the text; a text without a card keeps its pre-5.13 bytes.
- `url` must be an `https` URL of at most 2048 UTF-8 bytes that is, character for character, one of the body's web
  links (the same detection that makes a link tappable: trailing punctuation and unbalanced brackets are not part of
  it). The sender sends a card only for such a url (the draft's FIRST https link); a receiver drops a card whose url
  is not one of the body's links — the text is kept.
- `title` (≤ 200 characters) and `description` (≤ 300) are already-plain metadata. The sending device strips
  HTML tags and decodes entities once when ingesting the fetched page. Later draft, send, receive, storage and
  display boundaries remove control / format (zero-width, bidi) / private-use characters, collapse whitespace and
  enforce those length caps, without parsing tags or decoding entities again. Literal `<vector>` and `&amp;` text
  therefore survives an encrypted round trip unchanged. Cards render metadata verbatim, never as HTML or markdown.
- `image` is the **existing** encrypted attachment pointer of "Attachment files" below (attachmentId, contentType,
  digest, key, nonce, size, viewOnce = false, width, height): the sender's own stripped, re-encoded JPEG thumbnail
  (≤ 1024 px), sealed with the chunked AEAD and uploaded to the object store like any attachment. It is never a remote
  URL: a receiver downloads it from the relay's object store after the ack (digest before decrypt) and never contacts
  the linked site. A malformed pointer drops only the image.
- Decoding is tolerant: a `linkPreview` that is not an object, lacks a string `url`, has a non-https `url`, or carries
  mistyped fields never turns the text into `.unsupported` — the card (or just the bad field) is dropped.
- A card is currently generated only in loaded direct conversations. Group composers keep sending the
  original clickable text without a generated card, matching their current transport capabilities.
- Metadata is fetched ONLY on the sending device, only with "Generate link previews" on — automatically since
  MSGR-5.20-IOS, once the draft's first https link is complete (text follows it, or it was pasted whole — a link
  still being typed is never fetched) and stayed unchanged for the composer's debounce (no Generate
  action; a removed card is not regenerated while that link stays): https only, a 10 s budget, at most 3 redirects each re-validated, loopback / private / link-local
  targets refused, 1 MiB of HTML and 5 MiB of image read at most, HTML read as text (no script, no WebView). Relay
  APIs and pushes stay content-free.
- The shared fixture both clients decode is `Tests/Fixtures/link-preview.json` (pinned by `LinkPreviewContentTests`):
  `full`, `minimal` and `urlAbsentFromBody` must re-encode to exactly their bytes; `malformedPreview` and `httpURL`
  decode to the text without a card; `malformedImage` keeps the card without its image; `unknownFields` ignores the
  unknown fields and the mistyped `title`.

### Typing indicators (MSGR-4.22-IOS)

- A `typing` document is sent 1:1 in envelope type **`typing`** on every device of the batch (and of its one
  409 / 410 retry), never `prekey` / `ciphertext`: the relay cannot read the document, so that tag is the only thing
  its push decision can key on (MSGR-5.16-SERVER: a `typing` envelope wakes no one with an alert). The ciphertext is a
  PreKeySignalMessage or a SignalMessage; a receiver reads it as the former when it parses as one. The document bytes
  are unchanged.
- A receiver applies a `typing` envelope's document exactly as one in a `prekey` / `ciphertext` envelope (the Typing
  indicators setting, message-request and block rules unchanged), and still applies a `typing` document from an older
  peer in a `prekey` / `ciphertext` envelope. A `typing` envelope LibSignalClient refuses is only recorded as
  processed (and acked): an ephemeral signal never becomes an Undecryptable row.
- Rollout: a client that predates the tag records a `typing` envelope as an unsupported envelope type and shows no
  indicator until it updates; no message is ever lost, because texts keep their `prekey` / `ciphertext` type.

### Typing in a group: `groupId` (MSGR-22.4-IOS)

- `typing` carries an optional `groupId` (MSGR-22.1-ANDROID's field, MSGR-22.3-DESKTOP reads and writes the same):
  the group conversation the sender is typing in. A `typing` without it is a 1:1 signal, byte for byte the document
  it always was (the two vectors above are unchanged). A `groupId` that is present but not one UUID string (the
  `groupKey` rule) makes the whole document Unsupported; it is never re-read as a 1:1 signal.
- A receiver applies a `typing` with a `groupId` to THAT group's entry, only when it holds the group and the sender is
  an active member (`admin` / `member`); an unknown `groupId` (or a stranger, a pending or removed member) changes
  nothing. Without one it goes to the sender's 1:1 conversation. A `typing` with a `groupId` is NEVER applied to a 1:1
  conversation. It may arrive through the group send path (sender-key encrypted, `PUT /groups/{id}/messages`, envelope
  `groupId`-tagged: a document naming another group is ignored) or 1:1; either way only the guid is recorded — no row.
- An entry clears on that member's `stopped`, when a message from that member lands in that conversation, or 15 s after
  its last `started` (`TypingThrottle.incomingDisplay`). iOS keeps it in memory only (`TypingState`) and shows it in
  the chat list (MSGR-22.4-IOS), hidden while Typing indicators is off and for blocked, muted or request chats.
- The two group vectors below are the normative sender bytes, copied byte for byte from msgr-android's
  docs/content-schema.md (`typing-started-group` / `typing-stopped-group`, its producer's key order — `groupId` last,
  not sorted). iOS receives them (decoding is key-order tolerant; pinned through the production
  `EnvelopeProcessor` by TypingGroupVectorTests) and, since MSGR-22.2-IOS, sends them: a group composer's typing goes
  through the group send path (`MessageSender.sendGroupTyping`, batch items envelope type `ciphertext` like every group
  batch, the one type a member's group decrypt admits), encoded in exactly this key order (GroupTypingSendTests
  decrypts the batch and compares it with these vectors). The group SENDER piece must reproduce exactly these bytes;
  byte identity with msgr-android is proven (TypingGroupVectorTests). Byte identity with MSGR-22.3-DESKTOP is NOT
  proven: it is an open dependency on that ticket, which has not landed its vector (msgr-desktop's main carries no
  group typing document), so the Desktop comparison skips by name — a skip, never a pass — until one lands, and any
  other bytes then fail it.

### Calls (MSGR-8.3-IOS)

- A `call` document is sent 1:1 through the peer's existing Signal session in envelope type **`call`** (the
  ciphertext is a PreKeySignalMessage or a SignalMessage; a receiver reads it as the former when it parses as one), so
  the relay sees only that a call step passed, never the SDP, the DTLS fingerprint that binds the media keys, or any
  ICE candidate (which carry IP addresses).
- A receiver never stores a call step as a message row: it records the envelope as processed in the decrypting
  transaction and hands the step to its call coordinator after the commit (then acks). A `call` document arriving in
  any other 1:1 envelope type is handled the same way; anything else in a `call` envelope is only recorded.
- An `offer` whose envelope (server) timestamp is more than 60 s before the receiver's clock is stale: no media is
  started and it is reported as a missed call. An `offer` with a new `callId` while another call is active is answered
  with exactly one `busy` for that `callId`; the active call is untouched.
- Nothing is sent to (and no call rings from) a conversation that is a pending message request or blocked.
- MSGR-8.4-IOS: a video call writes `"video":true` on EVERY step of the call (offer, answer, ice, hangup, busy) and
  uses the same envelope type and session as a voice call; there is no separate video document and no wire field for
  the camera being on or off (that stays local to each device). A receiver keeps the offer's flag for the call.

### Group messages (MSGR-6.3-IOS)

A group message is an ordinary `text` document, padded as below and encrypted ONCE with LibSignalClient's
`groupEncrypt` (sender key, distribution id = the group id). `PUT /groups/{id}/messages` carries those same bytes for
every member device with envelope type `ciphertext`; the relay delivers each copy with a `groupId` tag, and a receiver
runs `groupDecrypt` for any envelope carrying one. Anything but a `text` or an `attachment` (below) arriving that way is
Unsupported (group typing and group stories have their own sections).

Group attachments (MSGR-6.12-IOS): an `attachment` document — the same pointer files (`attachmentId`, `key`, `nonce`,
`digest`, `size`, `contentType`, …) and optional caption `body` — that also carries `groupId`, the group's lowercase
UUID, is a valid group fan-out document. The sender uploads the sealed file ONCE, then group-encrypts the document
ONCE and sends it in ONE `PUT /groups/{id}/messages` with envelope type `ciphertext`, exactly like a group text; every
member gets the same pointer. A receiver group-decrypts it and stores it in that group's conversation, its files
pending and downloaded after the ack like a 1:1 attachment, only when the document's `groupId` names the same group
as the envelope's tag (one naming another group, or none, is ignored: only the guid is recorded) and the sender is an
active member (`admin` / `member`) of a group it holds — the same roster rule as a group text, so a stranger, a pending
joiner or a removed member writes nothing. Like a group text, it earns no 1:1 delivery receipt. `groupId` is an
OPTIONAL field: a 1:1 attachment omits it and keeps its bytes (the two attachment vectors are unchanged); one that is
present but not one UUID string makes the document Unsupported, and an attachment WITH `groupId` arriving 1:1 is
Unsupported — it is never filed in a 1:1 conversation. A camera capture sent to a group (MSGR-31.14-IOS) is this same
document. The canonical encoding stays sorted (`groupId` between `expireTimerSeconds` and `kind`); see the "Group
photo attachment" vector.

### Group sent sync (MSGR-6.19-IOS)

The relay delivers a group batch to the sender's own other devices too, but they cannot read it (no sender key or
group key ever goes to the own aci). So after every ACCEPTED group `text` and group `attachment` (the
`PUT /groups/{id}/messages` answered 2xx), the sending device also sends its other devices a `sentSync` — exactly the
1:1 own-device copy above (the same `submitSync` fan-out: `GET /devices`, ONE `PUT /messages/{own aci}` of envelope
type `sync` entries for the own aci's other devices only, one 409 / 410 retry) — that names the group instead of a
peer:

- `groupId` is the group's lowercase UUID and `destinationAci` is ABSENT (a group has no 1:1 destination). Leaving
  it out is deliberate: a receiver that predates this section finds no destination and only records the copy, where
  any aci there (even the own one) would have been filed as a bogus 1:1 chat. A writer MUST omit it; a reader that
  finds a valid `groupId` routes on it and ignores any `destinationAci`.
- `timestamp` and the nested `content` are the group message's own: the nested document is the exact group `text`
  or `attachment` (the attachment keeps its own `groupId`). Keys stay sorted (`content`, `groupId`, `kind`,
  `timestamp`, `v`).
- A `groupId` that is present but not one UUID string makes the document Unsupported — never re-read as a 1:1 copy.
- It is best effort: a refused or failed copy never fails the group send, and a group send that was not accepted
  sends no copy. iOS sends it from the composer's group text and group attachment paths (so the share inbox's image
  too); Note to Self, typing, stories and the camera's multi-chat send (which sends no 1:1 copy either) send none.

A receiver applies a group `sentSync` ONLY from an envelope of type `sync` whose source is its own aci (and whose
sender identity key is the account's); from any other aci the envelope is refused before decrypting. A copy of a
`text` naming a group the receiver holds is stored as ONE outgoing message, status sent, in THAT group's
conversation, never unread; a copy already held at that timestamp in that conversation (a replay under a new guid)
adds nothing. A copy naming a group the receiver does not hold writes nothing — no row, no placeholder group, no
conversation — and only its guid is recorded. iOS stores only the `text` copy; the copy of a group `attachment` is
recorded guid-only (as the 1:1 attachment copy is), so a desktop must not expect an attachment row from an iOS
linked device. See the "Group sent sync" vector.

### Group disband (MSGR-33.15-IOS; the contract of MSGR-33.1-SERVER / 33.3 / 33.4 / 33.5)

An admin disbands a group with `DELETE /v1/groups/{id}` (204; a member or pending caller gets 403, an unknown id 404).
The relay deletes the group, its roster and its invite link in one transaction, and from then on every group route
answers 404 for that id. After the 204 the admin's client sends

`{"groupId":"<id>","kind":"groupDisband","timestamp":<ms>,"v":1}`

1:1 — ordinary session encryption, envelope type `ciphertext`, `PUT /v1/messages/{aci}`, NEVER the group's sender
keys — to every device of every member on its last-known roster except the sending device (its own other devices
included). `groupId` is the group's lowercase UUID; anything else (or a missing field) makes the document
Unsupported. The keys are already in sorted order, so the canonical encoder writes the vector below byte for byte.

iOS sends it from Group info's Disband group (MSGR-33.4-IOS, `GroupManager.disband` → `MessageSender+GroupDisband`):
DELETE first, then the documents to the roster read before the DELETE (other members through the ordinary 1:1 fan-out,
its own other devices through the own-device path without the `sync` retype), then the ONE local wipe. Like every 1:1
send, an entry is `prekey` while the session is unacknowledged and `ciphertext` after it — never `sync` — and an account
with no other device sends no own-aci batch. A 403 or a network failure sends and deletes nothing; a 404 wipes only.

A receiver never acts on the document alone. A document for a group it does not hold, or from a sender who is not an
active member (`admin` / `member`) of its stored roster, is acked and dropped (no request, no record). Otherwise it
records the group as pending confirmation (no message row, no
conversation, no message request, no notification — the document never touches the sender's 1:1 chat), acks the
envelope, and then calls `GET /v1/groups/{id}`:

- 404: the group is wiped (below);
- 200 or 403: the document is dropped and nothing is deleted;
- a network error (or any other answer): nothing is deleted and the confirmation is retried on the next connect.

Any client that gets 404 from any group route for a group it holds wipes it the same way. Wiping deletes the group's
conversation, every message, reaction, pin, draft and attachment file, its group key and sender keys, and cancels its
delivered and pending notifications, leaving no system row; the database part is one transaction. A wiped group is
remembered: any later group-tagged envelope for it (and any 1:1 `groupKey` / `senderKeyDistribution` naming it) is
acked and dropped without recreating the group, any 1:1 conversation or a notification. See the "Group disband"
vector.

### Screenshot policy (MSGR-33.10-IOS; the contract of MSGR-33.9-ANDROID / 33.11-DESKTOP)

A person can require that the other person's devices block screenshots in a 1:1 chat. The sender states its
requirement of the other person with

`{"blockScreenshotters":true,"kind":"screenshotPolicy","timestamp":<ms>,"v":1}`

(`false` withdraws it). The keys are already sorted, so the canonical encoder writes the vector below byte for byte.
It is always sent 1:1 (envelope type `ciphertext` / `prekey`, never a group fan-out) to every device of the peer, and
as a `sentSync` (nested `content`, "Sent sync") to the sender's own other devices. It is never an unread count, a
conversation, a message request or a notification. MSGR-33.17-IOS: when a document CHANGES the stored requirement it adds
one untyped system row to the chat, in the same transaction (see "Requirement rows" below).

A receiver keeps, per chat and **per direction**, the requirement with the newest `timestamp`: a document whose
`timestamp` is not newer than the stored one (an equal one included) changes nothing. The peer's document only ever
moves the PEER's requirement of this device; the own other device's `sentSync` only ever moves this account's own
requirement of the peer. Each person controls only their own requirement, so nothing one side sends can clear the
other's. A document from a sender with no conversation here, or from a blocked sender, records only its envelope.

While a requirement is on, every outgoing 1:1 text in that chat also carries `"blockScreenshotters":true` (written only
when `true`, so a text without a requirement keeps its bytes), so a peer that lost its state relearns it from the next
text: a text with the field raises the stored peer requirement to `true` at the text's `timestamp` when that is newer.
A text WITHOUT the field never clears it. The field is read only from a JSON boolean; anything else is ignored and never
costs the text. See the "Screenshot policy", "Text with a screenshot requirement" and "Screenshot policy sent sync"
vectors.

A group's requirement is not a document: the relay holds a plaintext `blockScreenshotters` boolean on the group
(default `false`, MSGR-33.2-SERVER), returned by `GET /v1/groups/{id}` and settable in `POST` and `PATCH` by an admin
only (403 for anyone else).

#### Requirement rows (MSGR-33.17-IOS)

A requirement change shows as one centred, muted system row, styled like the disappearing-messages row. It is untyped
(no `system_type`), so no notification lookup selects it, it bumps no unread count and a received policy still owes no
notification. It is written only when the stored VALUE changes: a stale or equal document, a newer document with the
same boolean (it moves only the stamp), a first-ever `false` and a text that re-teaches the requirement add none.

| Change | Row |
|---|---|
| This device's toggle, or another own device's `sentSync`, to `true` / `false` | "You required screenshot blocking" / "You stopped requiring screenshot blocking" (outgoing) |
| The peer's document to `true` / `false` | "<Name> requires screenshot blocking" / "<Name> stopped requiring screenshot blocking" (the chat's title, or "Unknown", never an aci) |
| A group's fetched `blockScreenshotters` changes | "Screenshot blocking is now required in this group" / "Screenshot blocking is no longer required in this group" |
| A group admin's own PATCH on this device | the "You …" row; the refresh that follows finds no difference |
| A group's fetched `blockScreenshotters` changes and this account is the group's ONLY admin (stored and fetched roster) | the "You …" row (outgoing) |
| Another own device's group `sentSync` of a `screenshotPolicy` (this account's admin change) | the "You …" row (outgoing); a group-form row the fetch wrote first for that change is rewritten into it |

A group's first fetch (an unstored or unconfirmed group) establishes its baseline silently. The relay's GET carries no
actor, so the admin's device that sent the accepted PATCH also sends its OTHER devices a group `sentSync` ("Group sent
sync": `groupId`, `timestamp`, nested `content`) whose content is
`{"blockScreenshotters":<new value>,"kind":"screenshotPolicy","timestamp":ms,"v":1}` — best effort, like every
own-device copy, and no new kind (a receiver predating it only records it). A receiving own device holding the
confirmed group sets the stored flag and writes the "You …" row when the flag differs (the next fetch then finds no
difference); when a fetch already stored the value and wrote the group form for this change as the chat's latest
requirement row, that row is rewritten into the "You …" row. MSGR-11.263-IOS: own-device group copies are ordered per
group, newest `timestamp` wins: a copy applies only when its `timestamp` is newer than the newest one already applied
for that group (equal: `true` wins), so an older or equal copy that arrives late changes nothing, and the sending device
sends the copy after the group key distribution. The relay stays authoritative: the next fetch stores what it returns
(it carries no stamp). Without the copy, the fetch alone attributes the change only when this account is the only admin on both
the stored and the fetched roster (nobody else can have made it, 403 for non-admins); otherwise it shows the group form.

#### Lock feedback (MSGR-33.16-IOS)

A device that is locked out of a chat (the other side requires screenshot blocking while this device's Block screenshots
is off) tells the other person, so their chat can say why nothing is being read. The state is one document,
`{"kind":"screenshotLock","locked":<bool>,"timestamp":<ms>,"v":1}`, and its rules are the contract of
MSGR-33.9-ANDROID / 33.11-DESKTOP:

- **Sent** 1:1, as envelope type `ciphertext` / `prekey`, to every device of the peer; never as a `sentSync`, never to
  this account's other devices, never in a group (a locked group chat sends nothing), and never in a `sync`, `typing` or
  `call` envelope.
- **When**: whenever this device's lock state for a direct chat differs from the last state it sent for that chat,
  including the first evaluation after install. A chat with no last-sent state counts as `false`, so only an already
  locked chat reports then. The timestamp is later than the chat's previous report.
- **Received** per sending DEVICE: the receiver keeps the newest `timestamp` for each of the peer's devices (an equal or
  older one changes nothing). The banner is shown while ANY of the peer's devices last reported `locked: true`, and goes
  once every device's newest report is `false`. Nothing time-based clears it, and it survives a relaunch. A peer device
  the relay reports as removed or re-registered (409 `extraDevices` / 410 `staleDevices` on any send to that peer) stops
  counting: this receiver drops its stored report (MSGR-11.268-IOS, receiver-local, no wire change). Until such a send,
  a removed device's last `locked: true` keeps the banner.
- **Banner** above the composer, in its own row (never over it; the composer still sends):
  "<Name> can't read this chat until they turn on Block screenshots." (ASCII apostrophe).
- **No row, unread count, conversation, message request or notification**, from the app or the notification extension.
- A `locked` that is not a JSON boolean, or a missing `timestamp`, makes the document Unsupported. A `screenshotLock` in
  a group, `sync`, `typing` or `call` envelope, or from this account's own aci, records only its guid.

### Group state (`stateCiphertext`, MSGR-6.3-IOS)

The group's name, description, avatar and timer never reach the relay in plaintext. Clients seal the canonical JSON
`{"avatarAttachmentId":"…","description":"…","name":"…","timerSeconds":<n>}` (same canonical encoding as below;
`avatarAttachmentId` omitted when there is none; `timerSeconds` 0 = off) with **AES-256-GCM** under the 32-byte group
key and send CryptoKit's combined form: a fresh random 12-byte nonce, then the ciphertext, then the 16-byte tag. No
padding, no associated data. For example the artboard group's state is
`{"description":"Building updates and meeting notes","name":"Tenants Union","timerSeconds":2419200}` before sealing.

Every re-seal (a rename, a description or timer change, a key rotation) carries `avatarAttachmentId` over unchanged;
only setting or removing the photo changes it, and a removal re-seals WITHOUT the field.

#### Group photo (`avatarAttachmentId`, MSGR-6.16-IOS; adopted from msgr-desktop `groups-codec.ts`)

The state names the photo only by its attachment id; no document carries a file key. So the key is derived from what
every member already holds:

- **Key** = HKDF-SHA256(IKM = the 32-byte group key, salt = empty, info = the UTF-8 bytes `msgr-group-avatar-v1`,
  one `0x00` byte, then the attachment id as a lowercase UUID string), 32 bytes. A key that is not 32 bytes or an id
  that is not a lowercase UUID is refused.
- **Blob** (what the uploader PUTs through `POST /v1/attachments/upload-url`) = a fresh random 12-byte base nonce, then
  the [chunked AEAD](#chunked-aead-attachment-blobs) of the JPEG under that key and nonce. A fresh nonce per upload
  means a relay that repeats an attachment id never gets two photos under one key and nonce.
- **Integrity** is the AEAD tags: the state carries no digest, so "digest-checked" for a group photo means every chunk
  verified (an altered, truncated or misaddressed blob fails to open).
- **Reading**: on a group refresh whose state opened, a reader fetches `GET /v1/attachments/{id}/download-url` and the
  presigned object (no `Authorization`) only when the id differs from the photo it already holds; a state with no id
  clears the held photo (initials again); a failed download or a blob that does not open keeps the previous photo.
  iOS runs this pass off the refresh's path (a send never waits on it), at most one per group, refuses a blob over
  `12 + 32 MiB + 16 × 32` bytes (the sealed form of msgr-desktop's 32 MiB picker limit) before reading or opening it,
  and retries a failed id only after a backoff (60 s, doubling, at most 6 h).
- The photo is sealed under the group key current at upload; a later key rotation keeps the id, so a member who joins
  after a rotation cannot open it until someone sets the photo again (named limitation, shared with desktop).

Cross-client vector (written by msgr-desktop's production `groupAvatarKey` / `sealGroupAvatar` / `sealGroupState`
through `scripts/group-avatar-vector.mjs`; committed as `Tests/Fixtures/group-avatar-vector-v1.json`, pinned by
`Tests/MsgrProtocolTests/GroupAvatarCipherTests.swift` and driven end to end by `GroupManagerAvatarTests`):

| Field | Value |
| --- | --- |
| group key | 32 bytes of `0x66` |
| attachment id | `6a3f0c2e-91b4-4d7a-8e15-2f9c0b7d4e61` |
| base nonce | 12 bytes of `0x77` |
| derived key | `65a425f81006c2c23766a16072a7f8c06711d8bfee3a85918922cd941cccad70` |
| JPEG (desktop-sanitized `Tests/Fixtures/gps-exif.jpg`), SHA-256 | `d447bf7c5045e0bebd631f68bbc58b8343374c76da0c86cc8f3d10067be17e7a` |
| blob (nonce ‖ chunked AEAD), SHA-256 | `40381bd0a11f8eb0ce5babf755884f350a918ebb42600896c61728ada3854809` |

The fixture also holds the state desktop seals with the photo (`stateWithAvatar`) and after removing it
(`stateRemoved`), both under state nonce 12 bytes of `0x88`.

### Attachment files

Each element of `attachments` describes one file whose bytes live, sealed, in the object store (MSGR-5.1-SERVER). The
key that opens them travels **only here**, inside the Signal-encrypted envelope; the relay never sees it.

| Field | Type | Meaning |
| --- | --- | --- |
| `attachmentId` | string | The server-minted id from `POST /v1/attachments/upload-url` (a lowercase UUID). The receiver fetches `GET /v1/attachments/{attachmentId}/download-url`. |
| `contentType` | string | The MIME type. Images are always `image/jpeg` (re-encoded without metadata), except a GIF (recognised by its bytes), which is `image/gif`: re-encoded as a GIF keeping only its frames, delays and loop count (MSGR-5.15-IOS); a voice message is `audio/mp4` (AAC in `.m4a`). This field travels only inside the encrypted document — the relay and the object store never see a content type. |
| `digest` | base64 | SHA-256 of the **ciphertext** (32 bytes). The receiver verifies it before decrypting anything. |
| `duration` | integer, optional | A voice message's or video's length in **milliseconds**. |
| `expireAfterSendSeconds` | integer, optional | A video selected with Send video expires this many seconds after the message's `timestamp`, whether opened or not. Valid only on a non-view-once `video/*` file, from 1 through 86,400 seconds. |
| `fileName` | string, optional | The original name, for files (images carry `.jpg`). |
| `height`, `width` | integers, optional | An image's pixel size, after downscaling and orientation. |
| `key` | base64 | The 32-byte AES-256 key of the chunked AEAD below. |
| `nonce` | base64 | The 12-byte base nonce of the chunked AEAD below. |
| `size` | integer | The **plaintext** byte count. |
| `viewOnce` | bool | A view-once image: shown full-screen once, then deleted by the receiver. |

Binary fields are standard base64 (RFC 4648 §4, `+` and `/`, with `=` padding). A receiver treats the whole document
as **Unsupported** when `attachments` is missing or empty, or any file lacks (or mistypes) a required field, has an
`attachmentId` that is not a UUID, a `key` that is not 32 bytes, a `nonce` that is not 12 bytes, a `digest` that is not
32 bytes, or a negative `size` / `duration`. An invalid `expireAfterSendSeconds` also makes the file unsupported.

Send video uses 86,400 seconds, or the conversation's shorter timer, without changing that setting. The sender also
writes that duration in the attachment document's `expireTimerSeconds` for clients that still count from the first
read. A receiving iOS client computes the expiry when it stores the message, drops an already expired video before
downloading it, and excludes the timed video from backups.

## Chunked AEAD (attachment blobs)

The object store only ever receives the output of this construction (identical in MSGR-5.4-ANDROID, MSGR-5.5-IOS,
MSGR-9.2-ANDROID and MSGR-9.3-IOS). It is AES-256-GCM (Apple CryptoKit on iOS) with a fresh random 32-byte key and
12-byte base nonce per attachment:

- The plaintext is split into 1 MiB (1 048 576-byte) chunks, the last possibly shorter; an empty input is **one** empty
  final chunk.
- Chunk `i` (from 0) uses the 12-byte base nonce with its last 4 bytes XORed with `i` as a big-endian uint32, and
  AAD = `i` as a big-endian uint32 followed by one byte, `0x01` on the final chunk and `0x00` otherwise. So no two
  chunks share a nonce, and reordering, dropping or truncating chunks (or appending bytes) fails to open: a reader
  treats the chunk that ends the stream as final, and only a chunk the sender sealed as final verifies that way.
- The output is each chunk's ciphertext followed by its 16-byte tag, concatenated: `size + 16 × max(1, ⌈size / 1 MiB⌉)`
  bytes. The server's 100 MiB cap applies to this ciphertext length.

Test vector: key = 32 bytes of `0x44`, base nonce = 12 bytes of `0x55`, plaintext = 1 048 676 bytes where byte `n` =
`n mod 251` → output of 1 048 708 bytes whose SHA-256 is
`2692b291c6c5b0079c360ea89925b29d1f16a6d56a636b93fd013b72dc0ddefa` (pinned by
`Tests/MsgrProtocolTests/AttachmentCipherTests.swift`).

The parameters and vectors are also machine-readable in `contracts/schemas/chunked-aead-v1.json`, the shared fixture
`contracts/msgr-5-5-ios.yaml` publishes for the other three tickets; `AttachmentCipherTests` reproduces it.

## Canonical encoding (what a sender writes)

- UTF-8 JSON with **no whitespace** anywhere (no spaces after `:` or `,`, no newlines).
- Object keys **sorted** in ascending byte order at every level (so `quote`'s keys are `authorAci`, `text`,
  `timestamp`). An absent optional field is omitted, never `null`. Exceptions with a fixed contract order:
  `nicknameSync`, stories, and a `typing` WITH `groupId` (`v, kind, action, timestamp, groupId`, the group vectors'
  bytes — "Typing in a group"); a 1:1 `typing` stays sorted.
- Strings escape only what JSON requires: `"` as `\"`, `\` as `\\`, and U+0000–U+001F as `\b`, `\f`, `\n`, `\r`,
  `\t` or `\u00XX` (lowercase hex digits). `/` is **not** escaped, and every other character (including non-ASCII and
  emoji) is written as raw UTF-8, never `\uXXXX`.
- Integers are plain decimal, no exponent, no fraction.

Swift: `JSONEncoder` with `outputFormatting = [.sortedKeys, .withoutEscapingSlashes]`. Kotlin: serialise the fields
in sorted order yourself (kotlinx.serialization and Gson keep declaration order by default) and disable HTML escaping.

## Padding

Before encryption the canonical bytes are padded with `0x00` bytes up to the **next** multiple of 160:
`padded = (n / 160 + 1) * 160` (integer division), so a 159-byte document becomes 160 bytes and a 160-byte document
becomes 320. After decryption a receiver strips every trailing `0x00` (a JSON document never ends in one).

## Reading (what a receiver accepts)

- Any key order and any whitespace; unknown fields are ignored.
- A document that is not JSON, has `v` other than `1`, has an unknown `kind`, or lacks (or mistypes) a field its
  kind requires is **Unsupported**: it is stored as an "Unsupported message" system row at its own integer
  `timestamp` (or the envelope's), never dropped and never an error.

## Vectors

Each vector is the exact canonical byte string (the fenced line, UTF-8, no trailing newline) and its padded length.

### Text

Padded length: 160 bytes.

```json
{"body":"hello","kind":"text","timestamp":1800000000000,"v":1}
```

(62 bytes before padding.)

### Text with a slash and non-ASCII

Padded length: 160 bytes.

```json
{"body":"Café at 6/7 🙂","kind":"text","timestamp":1800000060000,"v":1}
```

(74 bytes before padding.)

### Text with a quote

Padded length: 320 bytes.

```json
{"body":"Yes, reading it now. Sending notes tonight.","kind":"text","quote":{"authorAci":"5c1d7c4e-2b7a-4f1e-9a43-3c0b6a1d8e21","text":"Did the draft agreement come through?","timestamp":1800000000000},"timestamp":1800000240000,"v":1}
```

(234 bytes before padding.)

### Text with a profile key

Padded length: 160 bytes.

```json
{"body":"hello","kind":"text","profileKey":"ERERERERERERERERERERERERERERERERERERERERERE=","timestamp":1800000000000,"v":1}
```

(122 bytes before padding; the key is 32 × `0x11`.)

### Malformed profile key (the text is kept, the key is ignored)

Padded length: 160 bytes.

```json
{"body":"hello","kind":"text","profileKey":"EREREQ==","timestamp":1800000000000,"v":1}
```

(86 bytes before padding; the key decodes to 4 bytes, so it is dropped and the document reads as the plain `Text`
vector.)

### Delivery receipt

Padded length: 160 bytes.

```json
{"kind":"receipt","timestamps":[1800000240000],"type":"delivery","v":1}
```

(71 bytes before padding.)

### Read receipt

Padded length: 160 bytes.

```json
{"kind":"receipt","timestamps":[1800000000000,1800000060000,1800000240000],"type":"read","v":1}
```

(95 bytes before padding.)

### Typing started

Padded length: 160 bytes.

```json
{"action":"started","kind":"typing","timestamp":1800000300000,"v":1}
```

(68 bytes before padding.)

### Typing stopped

Padded length: 160 bytes.

```json
{"action":"stopped","kind":"typing","timestamp":1800000305000,"v":1}
```

(68 bytes before padding.)

### Typing started in a group (MSGR-22.4-IOS)

Android's `typing-started-group`, byte for byte: 117 bytes of JSON, padded to 160 bytes.

```json vector=typing-started-group bytes=117 padded=160
{"v":1,"kind":"typing","action":"started","timestamp":1700000000000,"groupId":"5e1b8a3c-0d2f-4b6a-9c7e-1f2a3b4c5d6e"}
```

### Typing stopped in a group (MSGR-22.4-IOS)

Android's `typing-stopped-group`, byte for byte: 117 bytes of JSON, padded to 160 bytes.

```json vector=typing-stopped-group bytes=117 padded=160
{"v":1,"kind":"typing","action":"stopped","timestamp":1700000002000,"groupId":"5e1b8a3c-0d2f-4b6a-9c7e-1f2a3b4c5d6e"}
```

### Reaction

Padded length: 320 bytes.

```json
{"emoji":"❤️","kind":"reaction","remove":false,"targetAuthorAci":"5c1d7c4e-2b7a-4f1e-9a43-3c0b6a1d8e21","targetTimestamp":1800000000000,"timestamp":1800000420000,"v":1}
```

(172 bytes before padding.)

### Reaction removed

Padded length: 320 bytes.

```json
{"emoji":"❤️","kind":"reaction","remove":true,"targetAuthorAci":"5c1d7c4e-2b7a-4f1e-9a43-3c0b6a1d8e21","targetTimestamp":1800000000000,"timestamp":1800000480000,"v":1}
```

(171 bytes before padding.)

### Story reply (story-reply)

Padded length: 320 bytes.

```json
{"body":"Count me in","kind":"text","storyContext":{"authorAci":"00000000-0000-4000-8000-000000000011","timestamp":1767303000000},"timestamp":1767312000000,"v":1}
```

(162 bytes before padding; MSGR-23.6-IOS, see "Story replies and reactions".)

### Story reaction (story-reaction)

Padded length: 320 bytes.

```json
{"emoji":"❤️","kind":"reaction","remove":false,"story":true,"targetAuthorAci":"00000000-0000-4000-8000-000000000011","targetTimestamp":1767303000000,"timestamp":1767312001000,"v":1}
```

(185 bytes before padding; MSGR-23.6-IOS, see "Story replies and reactions".)

### Edit

Padded length: 160 bytes.

```json
{"body":"Yes, reading it now. Sending notes at 9.","kind":"edit","targetTimestamp":1800000240000,"timestamp":1800000540000,"v":1}
```

(129 bytes before padding.)

### Pin

Padded length: 160 bytes.

```json
{"kind":"pin","targetAuthorAci":"5c1d7c4e-2b7a-4f1e-9a43-3c0b6a1d8e21","targetTimestamp":1800000000000,"timestamp":1800000600000,"unpin":false,"v":1}
```

(149 bytes before padding.)

### Unpin

Padded length: 160 bytes.

```json
{"kind":"pin","targetAuthorAci":"5c1d7c4e-2b7a-4f1e-9a43-3c0b6a1d8e21","targetTimestamp":1800000000000,"timestamp":1800000660000,"unpin":true,"v":1}
```

(148 bytes before padding.)

### Photo attachment (view once)

Padded length: 480 bytes.

```json
{"attachments":[{"attachmentId":"0f8e2a64-5b3c-4d1e-9a7f-2c6b8d4e1a35","contentType":"image/jpeg","digest":"IiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiI=","height":1536,"key":"ERERERERERERERERERERERERERERERERERERERERERE=","nonce":"MzMzMzMzMzMzMzMz","size":412337,"viewOnce":true,"width":2048}],"kind":"attachment","timestamp":1800000420000,"v":1}
```

(345 bytes before padding.)

### Voice message

Padded length: 480 bytes.

```json
{"attachments":[{"attachmentId":"7d2c9b10-3e4f-4a5b-8c6d-9e0f1a2b3c4d","contentType":"audio/mp4","digest":"q6urq6urq6urq6urq6urq6urq6urq6urq6urq6urq6s=","duration":42000,"key":"ZmZmZmZmZmZmZmZmZmZmZmZmZmZmZmZmZmZmZmZmZmY=","nonce":"d3d3d3d3d3d3d3d3","size":168902,"viewOnce":false}],"body":"Listen to this","kind":"attachment","timestamp":1800000480000,"v":1}
```

(359 bytes before padding.)

### Group photo attachment (MSGR-6.12-IOS)

Padded length: 480 bytes.

```json
{"attachments":[{"attachmentId":"0f8e2a64-5b3c-4d1e-9a7f-2c6b8d4e1a35","contentType":"image/jpeg","digest":"IiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiI=","height":1536,"key":"ERERERERERERERERERERERERERERERERERERERERERE=","nonce":"MzMzMzMzMzMzMzMz","size":412337,"viewOnce":false,"width":2048}],"body":"Meeting notes","groupId":"0f7a2b8e-6c1d-4f3a-9b2e-5d4c3b2a1f00","kind":"attachment","timestamp":1800000720000,"v":1}
```

(418 bytes before padding.) Sent through the group send path only; the group is the "Group key" vector's.

### Text with a disappearing-message timer

Padded length: 160 bytes.

```json
{"body":"hello","expireTimerSeconds":30,"kind":"text","timestamp":1800000540000,"v":1}
```

(86 bytes before padding.)

### Timer update (1 week)

Padded length: 160 bytes.

```json
{"expireTimerSeconds":604800,"kind":"timerUpdate","timestamp":1800000420000,"v":1}
```

(82 bytes before padding.)

### Timer update (off)

Padded length: 160 bytes.

```json
{"expireTimerSeconds":0,"kind":"timerUpdate","timestamp":1800000480000,"v":1}
```

(77 bytes before padding.)

### Group key

Padded length: 160 bytes.

```json
{"groupId":"0f7a2b8e-6c1d-4f3a-9b2e-5d4c3b2a1f00","key":"AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=","kind":"groupKey","revision":3,"v":1}
```

(140 bytes before padding.)

### Sender-key distribution

Padded length: 320 bytes.

```json
{"distributionMessage":"MwECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8gISIjJCUmJygpKissLS4v","groupId":"0f7a2b8e-6c1d-4f3a-9b2e-5d4c3b2a1f00","kind":"senderKeyDistribution","v":1}
```

(176 bytes before padding.)

### Sent sync

Padded length: 320 bytes.

```json
{"content":{"body":"there","kind":"text","timestamp":1800000600000,"v":1},"destinationAci":"7c9e2b4d-1a3f-4e5b-8c6d-0f1e2a3b4c5d","kind":"sentSync","timestamp":1800000600000,"v":1}
```

(180 bytes before padding.)

### Group sent sync (MSGR-6.19-IOS)

Padded length: 320 bytes.

```json
{"content":{"body":"see you at 7","kind":"text","timestamp":1800000780000,"v":1},"groupId":"0f7a2b8e-6c1d-4f3a-9b2e-5d4c3b2a1f00","kind":"sentSync","timestamp":1800000780000,"v":1}
```

(180 bytes before padding.) The own-device copy of a group text; the group is the "Group key" vector's. No
`destinationAci`.

### Group disband (MSGR-33.15-IOS)

Padded length: 160 bytes.

```json
{"groupId":"00000000-0000-4000-8000-0000000000aa","kind":"groupDisband","timestamp":1800000000000,"v":1}
```

(104 bytes before padding.) Always 1:1; the receiver confirms with `GET /v1/groups/{id}` before wiping.

### Screenshot policy (MSGR-33.10-IOS)

Padded length: 160 bytes.

```json
{"blockScreenshotters":true,"kind":"screenshotPolicy","timestamp":1800000000000,"v":1}
```

(86 bytes before padding.) Always 1:1; a receiver keeps the newest `timestamp` per chat and per direction.

### Screenshot lock (MSGR-33.16-IOS)

Padded length: 160 bytes.

```json
{"kind":"screenshotLock","locked":true,"timestamp":1800000000000,"v":1}
```

(71 bytes before padding.) Always 1:1; a receiver keeps the newest `timestamp` per sending device.

### Text with a screenshot requirement (MSGR-33.10-IOS)

Padded length: 160 bytes.

```json
{"blockScreenshotters":true,"body":"hello","kind":"text","timestamp":1800000000000,"v":1}
```

(89 bytes before padding.) Written only while the sender's requirement is on; the "Text" vector is the same text
without it.

### Screenshot policy sent sync (MSGR-33.10-IOS)

Padded length: 320 bytes.

```json
{"content":{"blockScreenshotters":true,"kind":"screenshotPolicy","timestamp":1800000900000,"v":1},"destinationAci":"7c9e2b4d-1a3f-4e5b-8c6d-0f1e2a3b4c5d","kind":"sentSync","timestamp":1800000900000,"v":1}
```

(204 bytes before padding.) The own-device copy, to the account's other devices only, in envelope type `sync`.

### Call offer (voice)

Padded length: 320 bytes.

```json
{"callId":"3f2b8c1d-4e5a-4b6c-9d7e-8f9a0b1c2d3e","kind":"call","sdp":"v=0\r\no=- 4611731400430051336 2 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\na=fingerprint:sha-256 AB:CD:EF\r\n","type":"offer","v":1,"video":false}
```

(210 bytes before padding; `\r\n` is JSON's escape, four bytes on the wire.)

### Call ICE candidates

Padded length: 320 bytes.

```json
{"callId":"3f2b8c1d-4e5a-4b6c-9d7e-8f9a0b1c2d3e","candidates":[{"candidate":"candidate:1 1 udp 41885439 203.0.113.7 3478 typ relay raddr 0.0.0.0 rport 0","sdpMLineIndex":0,"sdpMid":"0"}],"kind":"call","type":"ice","v":1,"video":false}
```

(234 bytes before padding.)

### Call hangup (timeout)

Padded length: 160 bytes.

```json
{"callId":"3f2b8c1d-4e5a-4b6c-9d7e-8f9a0b1c2d3e","kind":"call","reason":"timeout","type":"hangup","v":1,"video":false}
```

(118 bytes before padding.)

### Call busy

Padded length: 160 bytes.

```json
{"callId":"3f2b8c1d-4e5a-4b6c-9d7e-8f9a0b1c2d3e","kind":"call","type":"busy","v":1,"video":false}
```

(97 bytes before padding.)

### Linked-state snapshot request

Padded length: 160 bytes.

```json
{"kind":"snapshotRequest","timestamp":1800000900000,"v":1}
```

(58 bytes before padding.)

### Linked-state snapshot chunk

Padded length: 160 bytes.

```json
{"data":"eyJ2IjoxfQ==","index":0,"kind":"snapshotChunk","snapshotId":"5b1e2c3d-4f5a-4b6c-8d7e-9f0a1b2c3d4e","timestamp":1800000900000,"total":1,"v":1}
```

(150 bytes before padding; `data` is standard base64 of the snapshot bytes `{"v":1}` — a real snapshot is
`docs/linked-initial-state.md`'s document.)

### Unknown kind (stored as an Unsupported system row)

Padded length: 160 bytes.

```json
{"kind":"sticker","pack":"cats","timestamp":1800000360000,"v":1}
```

(64 bytes before padding.)

Reaction emoji validation: exactly one emoji grapheme, at most 64 UTF-8 bytes. Emoji presentation, skin tones, ZWJ sequences, regional-indicator flags and keycaps are accepted; free text, control characters and oversized sequences are unsupported. The same validation protects local and received reaction writes.

## Stories (MSGR-23.3-IOS)

Envelope type `story` carries either LibSignal PreKeySignalMessage or SignalMessage bytes, distinguished by parsing.
Its decrypted document has exactly one of `text` or `attachment` (one existing attachment pointer).
`text` requires `body`, `background` and `font`. Backgrounds are #3E6B14, #1F5F8B, #6B3FA0, #B4532A,
#1C2226 and #A8325E; fonts are display/body/mono. Optional caption, HTTPS link.url and UUID groupId are omitted
when absent, never null. A mistyped present field invalidates the whole story. Receipt stores the pointer only;
it never downloads media or follows links.

Unlike the older sorted-key kinds, stories use the committed Android vector order: v, kind, timestamp, text
(body, background, font) OR attachment (attachmentId, key, nonce, digest, size, contentType, viewOnce,
width, height, duration, fileName), caption, link (url), groupId. Missing pointer metadata is omitted.
JSON remains compact UTF-8 with unescaped slashes and the existing 160-byte zero padding. These literal bytes
are copied from Android's MSGR-23.2-ANDROID producer.
Tests/Fixtures/story-vectors.json retains the four shared vector identifiers.

Cross-client parity: the four vector lines below are byte-identical to msgr-desktop's `docs/content-schema.md`
(MSGR-23.4-DESKTOP, commit `7d06d2969d3b00ac04e54f2f74c522c62c9f55d5` on its main, itself a verbatim copy of
msgr-android's MSGR-23.2-ANDROID vectors), compared line for line (`rg -x -F` of the desktop file against this
one), including the 189 / 406 unpadded and 320 / 480 padded lengths desktop records.

### Story text (story-text)

Padded length: 320 bytes.

```json
{"v":1,"kind":"story","timestamp":1767225600000,"text":{"body":"Rally at noon","background":"#3E6B14","font":"display"},"caption":"See you there","link":{"url":"https://example.org/rally"}}
```

(189 bytes before padding.)

### Story group photo (story-photo-group)

Padded length: 480 bytes.

```json
{"v":1,"kind":"story","timestamp":1767225600000,"attachment":{"attachmentId":"5b0e4c1a-2f3d-4e6a-9b8c-7d1e0f2a3b4c","key":"ERERERERERERERERERERERERERERERERERERERERERE=","nonce":"IiIiIiIiIiIiIiIi","digest":"MzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzM=","size":48213,"contentType":"image/jpeg","viewOnce":false,"width":1080,"height":1920},"caption":"Tonight","groupId":"5e1b8a3c-0d2f-4b6a-9c7e-1f2a3b4c5d6e"}
```

(406 bytes before padding.)

### Rejected story-text-and-attachment

```json vector=story-text-and-attachment decode=unsupported kind=story
{"v":1,"kind":"story","timestamp":1767225600000,"text":{"body":"x","background":"#3E6B14","font":"body"},"attachment":{"attachmentId":"5b0e4c1a-2f3d-4e6a-9b8c-7d1e0f2a3b4c","key":"ERERERERERERERERERERERERERERERERERERERERERE=","nonce":"IiIiIiIiIiIiIiIi","digest":"MzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzM=","size":48213,"contentType":"image/jpeg","viewOnce":false}}
```

### Rejected story-http-link

```json vector=story-http-link decode=unsupported kind=story
{"v":1,"kind":"story","timestamp":1767225600000,"text":{"body":"x","background":"#3E6B14","font":"body"},"link":{"url":"http://example.org"}}
```

Invalid/refused/disabled/unauthorized stories commit guid-only and are acknowledged, never Unsupported system rows.
Accepted direct stories require an accepted unblocked conversation; groupId requires a confirmed group, current
local membership and a current non-pending sender on its roster (direct acceptance cannot bypass this).
Story rows and protocol state commit with the guid; storage failures roll back and remain retryable.
Identity changes still become changedUnverified; story callbacks do not create conversation notices.
`expiresAt = min(timestamp, receivedAt) + 86400000`, with checked integer addition.
Group stories (MSGR-23.15-IOS): the same document with `groupId` (the bytes above, nothing new) is sent once through
the group send path — sender-key encrypted, one `PUT /groups/{id}/messages`, every item envelope type `story` — never
as 1:1 story envelopes. The relay delivers each copy `groupId`-tagged; a receiver group-decrypts it (as msgr-android's
`GroupReceiver` does for any tagged envelope) and admits it only when the document's `groupId` names that same group.
Privacy's default-on stories column and clearing its rows share one transaction with the receive gate.
The later compose/viewer tickets own sending, downloading and playback.
