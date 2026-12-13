# Profile cipher (v1)

How msgr encrypts a private profile (MSGR-2.9-IOS). The server (MSGR-2.2-SERVER) stores and serves only the
ciphertexts below; the 32-byte **profile key** that opens them is shared client to client inside encrypted text
messages (`profileKey` in `docs/content-schema.md`) and never sent to the server. Android (MSGR-3.x) must produce and
accept the same bytes: the vectors at the end are pinned on iOS by
`Tests/MsgrProtocolTests/ProfileCipherVectorTests.swift`, which reads this file.

All cryptography is LibSignalClient's (`hkdf`, `Aes256GcmEncryption` / `Aes256GcmEncryptedData`); iOS uses no other
crypto library for profiles.

## Keys

- The profile key is 32 bytes from the system random source, created once per account (`local_profile`, v9) at the
  first registered launch — including an account upgraded from a build without profiles — and never replaced.
- Each field has its own AES-256 key: **HKDF-SHA256** (RFC 5869) with
  - input key material: the 32-byte profile key,
  - salt: empty (RFC 5869 then uses 32 zero bytes),
  - info: the UTF-8 string `msgr-profile-v1/name`, `msgr-profile-v1/about`, `msgr-profile-v1/avatar` or
    `msgr-profile-v1/flags`,
  - output: 32 bytes.

  A ciphertext of one field therefore never opens as another field.

## Sealing

- **AES-256-GCM**, a fresh random 12-byte nonce per seal, no associated data, 16-byte tag.
- The sealed form is `0x01 || nonce (12) || ciphertext || tag (16)`; `0x01` is the version byte. A receiver refuses any
  other version.
- **Name**: UTF-8, zero-padded to exactly **128** bytes before sealing (so every sealed name is 157 bytes and its
  length is hidden), sent as standard padded base64 (`nameCiphertext`). A name is at most 64 characters on iOS; UTF-8
  longer than 128 bytes, or holding a NUL byte, is refused, never truncated. No name seals the empty string.
- **About**: the same with a **512**-byte bucket (`aboutCiphertext`); at most 140 characters on iOS.
- **Avatar**: the JPEG bytes sealed once, unpadded; the raw sealed bytes (not base64) are PUT to the presigned object
  store URL. The sealed avatar is at most **1,048,576** bytes (the server's `AVATAR_MAX_BYTES`).
- **Flags** (MSGR-33.7-IOS, screenshot privacy): the canonical JSON `{"screenshotsAllowed":true}` or
  `{"screenshotsAllowed":false}` (no whitespace, that one key), UTF-8, zero-padded to exactly **32** bytes before
  sealing (so every sealed flags value is 61 bytes), sent as standard padded base64 (`flagsCiphertext`) in `PUT
  /v1/profile`. Only the **primary** device (deviceId 1) writes it, from its own Block screenshots setting (allowed =
  Block screenshots off), at launch and whenever the setting changes; a linked device never writes it and **omits** the
  key (absent, never `null`), and the relay keeps the stored value when a PUT omits it. A reader shows the warning dot
  only when the value opens to exactly the canonical `true` literal (trailing zeros stripped, nothing else): absent,
  not base64, a wrong version, a bad tag, a plaintext that is not 32 bytes or another JSON shape is no flag — the same
  as `false`.
- Opening: base64-decode (name / about / flags), check the version byte, split nonce / ciphertext / tag, authenticate and
  decrypt with the field key, then strip every trailing `0x00` (name / about). Any failure — not base64, a wrong
  version, too short, a bad tag (a wrong key or a tampered byte) — is one error; the receiver keeps whatever name it
  had before.

## What the server sees

`PUT /v1/profile` carries only `nameCiphertext`, `aboutCiphertext`, the optional `avatarKey` it issued and (primary
device only) the optional `flagsCiphertext`; `GET /v1/profile/{aci}` returns those ciphertexts, the account's public
identity key and a short-lived avatar URL. No profile ever carries a phone number.

## Vectors

Profile key `1111…11` (32 × `0x11`), nonce `2222…22` (12 × `0x22`) for all of them. Nonces are fixed here ONLY so the
vectors are reproducible; a real seal always uses a fresh random nonce.

### Vector: name

- field: `name`
- field key (hex): `426f902493abdf01c743656ac7c9a89d0b61412bae749e61a63851adfdab6678`
- plaintext (UTF-8): `Mara Lindqvist`
- sealed (base64): `ASIiIiIiIiIiIiIiIpmtwUSlstdschM+TaHlQh3vaSifYmYAShiLAfnonBEpYb/3YI1RTkbXxyhvA6DGtc2922tQe0ZKuh60m3VBMB6ao+nECyIJfXan7x5lLHiBbQOurtrlDGRCDEKjHtlBSFwQMqzbKjHLBR2O4i36jcBLqG4Bz4EhgipM5z7bYrTIZhnAjKAHScV3D5SeCYCRWQ==`

### Vector: about

- field: `about`
- field key (hex): `f76816813fe9c9f4cc459b923783769ee7fcfbdcd829fa22681e65e2c2adeadb`
- plaintext (UTF-8): `Out walking 🙂`
- sealed (base64): `ASIiIiIiIiIiIiIiImGiXcL2JScdfc2Mh3Sao77jHyr7Zcf/BYsTV5T1pMv1sFp5NYg1PxNgNR3LLd6BgZr0ALIwh75O5IT/ulErBHSZ9Sj92uVj3xbWZpkvQsKi2vDoUYE5p40c5WgVkuTrsznjjxY6F3+j0xCIEtImopL0CfV6LlqdO56ujdFPHxNnblPUWNdiqgOzg+3iG4syO3C++ke2fJT5bkIhIqkWRocXmO6W0n/aTucyeQP4Mx8NgikFs4fli1Uj4JiZkSbf3FtBT+It+ZqFoEqfUvkouiRsH4NaEDRccx3cVLomqliS8DjS9VMw64Bv6RRW1IhqODf2UDvnOFrsyKTNWBx7H5c6BhDkCZZTWplrq74Lkwd9Bh/+6o23dTiNjfra123mni0hwBYsyoC0iXpkokJjV0JzKcSoKR6S0VBMSFRcgUeObrLQyXcNlujb1AwBq7lpNYLjjXbiG42za0EVQezQSwVnpKGjvru9yh7PAJQsjyG7/U6mnEwWRVbMtAlsl/CDqwMIxvxTb/WVUMWy29TzOQYZcNh2UMjkhbNGejHmv9cCSyqmwhOmPrH1X8yYmEbKV9JBF7ZQeMNbkCCbHR5q90P6quE2lCfmIQf+dXQJQlKUAW5M53Z/RoUadat8Po3HxviY7dvqYoRNeRIaDfMUdQQmthc8fq6iggvntq/un3fCaHQMR4jWnsESFm+VnyqQxg==`

### Vector: avatar

- field: `avatar`
- field key (hex): `962840da3c9fa37f3d8af51e5e652919b59d17ca7349ad14b8dd96c780b5f68e`
- plaintext (hex): `ffd8ffe000104a464946`
- sealed (hex): `012222222222222222222222221a052124a905849381c0370cdcbb1f168b453a93d6b0de5df9e3`

### Vector: flagsTrue

- field: `flags`
- field key (hex): `b3e30dadc8f72c5589a137d39a1d243ad60abee4257c5179bdb19f353f787ee7`
- plaintext (UTF-8): `{"screenshotsAllowed":true}`
- sealed (base64): `ASIiIiIiIiIiIiIiIvq9mvSpXiHLI6Efj/Mgg0XHAxicJJqc/FlBVBTpQKZfvZWg2BTkpVjr5jqzrQWpqw==`

### Vector: flagsFalse

- field: `flags`
- field key (hex): `b3e30dadc8f72c5589a137d39a1d243ad60abee4257c5179bdb19f353f787ee7`
- plaintext (UTF-8): `{"screenshotsAllowed":false}`
- sealed (base64): `ASIiIiIiIiIiIiIiIvq9mvSpXiHLI6Efj/Mgg0XHAxicJJqO70BXTGnpQKZfCnFCtSrUh5mGHTmNTkTEtA==`

The field keys were cross-checked against an independent RFC 5869 implementation (Python's `hmac`), and the sealed
bytes against an independent AES-GCM implementation (CryptoKit, in the test only).
