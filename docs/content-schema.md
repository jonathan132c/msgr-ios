# Content document schema (v1)

The plaintext every msgr client encrypts with LibSignalClient for one 1:1 message, receipt, typing indicator,
disappearing-message timer change or group key / sender-key hand-off, and for one group message (MSGR-4.6-IOS; timers
MSGR-5.3-IOS; groups MSGR-6.3-IOS). MSGR-3.6-ANDROID must produce **the same
bytes** for the same document; the vectors below are pinned on iOS by `Tests/MsgrProtocolTests/ContentDocumentVectorTests.swift`, which reads this file.

## Shapes

`timestamp` values are milliseconds since the Unix epoch (64-bit integers). Acis are lowercase UUID strings.

| `kind` | Fields | Meaning |
| --- | --- | --- |
| `text` | `v`, `kind`, `timestamp`, `body`, optional `quote` = `{timestamp, authorAci, text}`, optional `expireTimerSeconds` | A text message. `timestamp` is the message's identity: receipts name it, and it equals the `PUT /messages` batch timestamp. `quote` (absent when the text quotes nothing) names the quoted message by its timestamp and author aci and repeats its text. `expireTimerSeconds` (MSGR-5.3-IOS; absent when the sender's chat has no disappearing-message timer) is the sender's timer in seconds: the receiver's copy expires that long after it is read, even if its own copy of the setting lags. A negative value makes the document Unsupported. |
| `receipt` | `v`, `kind`, `type` = `"delivery"` \| `"read"`, `timestamps` | The sender's messages with these `timestamp`s were delivered to (or read on) the device that sends the receipt. One read receipt lists every unread timestamp. |
| `timerUpdate` | `v`, `kind`, `timestamp`, `expireTimerSeconds` | MSGR-5.3-IOS: the sender changed the chat's disappearing-message timer to `expireTimerSeconds` seconds (`0` = off; the Timer screen offers 30, 300, 3600, 28800, 86400, 604800, 2419200 or a custom 1 – 2419200). The receiver stores it on the conversation and shows "<Name> set disappearing messages to <label>" (or "<Name> turned off disappearing messages"). A missing or negative `expireTimerSeconds` makes it Unsupported. |
| `typing` | `v`, `kind`, `action` = `"started"` \| `"stopped"`, `timestamp` | The sender started or stopped typing. `started` is sent at most every 10 s while the composer changes; `stopped` on send or after 5 s idle. A receiver shows `started` for 15 s, then clears it. |
| `groupKey` | `v`, `kind`, `groupId`, `key`, `revision` | MSGR-6.3-IOS, always sent **1:1** (never in a group fan-out): the group key of `groupId` (the server's lowercase UUID) at server `revision`. `key` is the 32-byte key, standard base64 with padding. A creator or admin sends it to each member device when the member is added or approved, and a new one to every remaining member whenever an active member is removed (the state is re-sealed under it in the same `PATCH`). A receiver stores it when it does not know the group yet or the sender is an active member and `revision` is not older than its own; a different key forgets every sender key of the group. A key that is not 32 bytes, a negative `revision` or an empty `groupId` makes it Unsupported. |
| `senderKeyDistribution` | `v`, `kind`, `groupId`, `distributionMessage` | MSGR-6.3-IOS, always sent **1:1**: the sender's LibSignalClient `SenderKeyDistributionMessage` (`serialize()`, standard base64) for distribution id = `groupId`. Sent to every member before the sender's first group message and again after every key rotation. A receiver processes it into its sender-key store (`processSenderKeyDistributionMessage`); one whose distribution id is not `groupId` is Unsupported. |

`v` is always `1`.

### Group messages (MSGR-6.3-IOS)

A group message is an ordinary `text` document, padded as below and encrypted ONCE with LibSignalClient's
`groupEncrypt` (sender key, distribution id = the group id). `PUT /groups/{id}/messages` carries those same bytes for
every member device with envelope type `ciphertext`; the relay delivers each copy with a `groupId` tag, and a receiver
runs `groupDecrypt` for any envelope carrying one. Anything but a `text` arriving that way is Unsupported.

### Group state (`stateCiphertext`, MSGR-6.3-IOS)

The group's name, description, avatar and timer never reach the relay in plaintext. Clients seal the canonical JSON
`{"avatarAttachmentId":"…","description":"…","name":"…","timerSeconds":<n>}` (same canonical encoding as below;
`avatarAttachmentId` omitted when there is none; `timerSeconds` 0 = off) with **AES-256-GCM** under the 32-byte group
key and send CryptoKit's combined form: a fresh random 12-byte nonce, then the ciphertext, then the 16-byte tag. No
padding, no associated data. For example the artboard group's state is
`{"description":"Building updates and meeting notes","name":"Tenants Union","timerSeconds":2419200}` before sealing.

## Canonical encoding (what a sender writes)

- UTF-8 JSON with **no whitespace** anywhere (no spaces after `:` or `,`, no newlines).
- Object keys **sorted** in ascending byte order at every level (so `quote`'s keys are `authorAci`, `text`,
  `timestamp`). An absent optional field is omitted, never `null`.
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

### Unknown kind (stored as an Unsupported system row)

Padded length: 160 bytes.

```json
{"kind":"sticker","pack":"cats","timestamp":1800000360000,"v":1}
```

(64 bytes before padding.)
