# Content document schema (v1)

The plaintext every msgr client encrypts with LibSignalClient for one 1:1 message, receipt, typing indicator or
disappearing-message timer change (MSGR-4.6-IOS; timers MSGR-5.3-IOS). MSGR-3.6-ANDROID must produce **the same
bytes** for the same document; the vectors below are pinned on iOS by `Tests/MsgrProtocolTests/ContentDocumentVectorTests.swift`, which reads this file.

## Shapes

`timestamp` values are milliseconds since the Unix epoch (64-bit integers). Acis are lowercase UUID strings.

| `kind` | Fields | Meaning |
| --- | --- | --- |
| `text` | `v`, `kind`, `timestamp`, `body`, optional `quote` = `{timestamp, authorAci, text}`, optional `profileKey`, optional `expireTimerSeconds` | A text message. `timestamp` is the message's identity: receipts name it, and it equals the `PUT /messages` batch timestamp. `quote` (absent when the text quotes nothing) names the quoted message by its timestamp and author aci and repeats its text. `profileKey` (MSGR-2.9-IOS, absent when the sender shares none) is the sender's 32-byte profile key as standard padded base64 (44 characters); it opens the sender's encrypted profile (`docs/profile-cipher.md`). `expireTimerSeconds` (MSGR-5.3-IOS; absent when the sender's chat has no disappearing-message timer) is the sender's timer in seconds: the receiver's copy expires that long after it is read, even if its own copy of the setting lags. A negative value makes the document Unsupported. |
| `receipt` | `v`, `kind`, `type` = `"delivery"` \| `"read"`, `timestamps` | The sender's messages with these `timestamp`s were delivered to (or read on) the device that sends the receipt. One read receipt lists every unread timestamp. |
| `timerUpdate` | `v`, `kind`, `timestamp`, `expireTimerSeconds` | MSGR-5.3-IOS: the sender changed the chat's disappearing-message timer to `expireTimerSeconds` seconds (`0` = off; the Timer screen offers 30, 300, 3600, 28800, 86400, 604800, 2419200 or a custom 1 – 2419200). The receiver stores it on the conversation and shows "<Name> set disappearing messages to <label>" (or "<Name> turned off disappearing messages"). A missing or negative `expireTimerSeconds` makes it Unsupported. |
| `typing` | `v`, `kind`, `action` = `"started"` \| `"stopped"`, `timestamp` | The sender started or stopped typing. `started` is sent at most every 10 s while the composer changes; `stopped` on send or after 5 s idle. A receiver shows `started` for 15 s, then clears it. |

`v` is always `1`.

### Profile keys (MSGR-2.9-IOS)

- `profileKey` is an optional **field** of `text`, not a new kind: a client that predates it ignores the unknown field
  and still shows the text, whereas a new kind would reach it as an "Unsupported message" row.
- A sender attaches its key to **every outgoing text**, so a conversation that predates profiles learns the key with
  its next text. It is **never** attached to `receipt` or `typing` documents: delivery receipts go automatically to
  anyone who messages the account (message requests included), so sharing the key there would hand the profile to
  strangers.
- A receiver accepts only standard base64 of exactly 32 bytes. Anything else — not a string, not base64, another
  length — is ignored and the text is still stored with no key learned; a malformed key never costs the message.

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

### Unknown kind (stored as an Unsupported system row)

Padded length: 160 bytes.

```json
{"kind":"sticker","pack":"cats","timestamp":1800000360000,"v":1}
```

(64 bytes before padding.)
