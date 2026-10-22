# Secure backups — recovery key, key derivation and request signing

MSGR-9.3-IOS. This is the cross-client secure-backup contract shared with MSGR-9.1-SERVER (which verifies the
signatures) and MSGR-9.2-ANDROID (which must derive the same keys), so a backup made on either client restores on the
other. The vector below is pinned by `RecoveryKeyTests` (MsgrCore), `BackupKeysVectorTests` and
`BackupRequestSignerTests` (MsgrProtocol), which read this file.

The archive format (gzip of JSON lines sealed with the chunked AEAD of `docs/content-schema.md`), paid-tier media,
restore and scheduling belong to MSGR-9.4-IOS … MSGR-9.7-IOS; this document covers what MSGR-9.3-IOS executes.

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
