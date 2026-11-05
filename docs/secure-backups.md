# Secure backups — recovery key, key derivation and request signing

MSGR-9.3-IOS. This is the cross-client secure-backup contract shared with MSGR-9.1-SERVER (which verifies the
signatures) and MSGR-9.2-ANDROID (which must derive the same keys), so a backup made on either client restores on the
other. The vector below is pinned by `RecoveryKeyTests` (MsgrCore), `BackupKeysVectorTests` and
`BackupRequestSignerTests` (MsgrProtocol), which read this file.

MSGR-9.4-IOS adds the archive, its sealed object and the free-tier upload ("Archive" and "Upload" below, pinned by
`BackupArchiveFixtureTests`, `BackupArchiveSealerTests`, `BackupArchiveEligibilityTests` and `BackupRunnerTests`).
Paid-tier media, restore and scheduling belong to MSGR-9.5-IOS … MSGR-9.7-IOS.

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
`title` is `""`; a group conversation's `groupId` is its `groups.id`. A file is archived as a pointer only while its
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

Archive (and, in MSGR-9.5-IOS, media) objects are the 12-byte random base nonce followed by the chunked AEAD of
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

1. re-derives the tier from `preferences.backup_tier_intent`; a paid intent with no paid provider (MSGR-9.5-IOS)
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
