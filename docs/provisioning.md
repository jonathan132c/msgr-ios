# Device-linking contract (provisioning)

How a phone (the account's primary device) hands its identity to a new desktop or tablet (MSGR-7.3-IOS; MSGR-7.2-ANDROID
implements the same bytes; the new-device side, MSGR-10.1-XREPO, opens exactly this). The server only relays: it
mints the one-time link code, routes the sealed envelope to the new device's socket, and never holds a key that could
open it (MSGR-7.1-SERVER).

## Flow

1. **New device** opens `WS /v1/provisioning/address` (no credential). Its first frame is `{"address": "<22
   base64url chars>"}`. It shows the QR code below.
2. **Phone** scans it (Settings → Privacy → Linked devices → Link new device; the scanner is the sensitive
   `.deviceLinking` screen) and parses it with `LinkingQRPayload` (MsgrCore). Anything the contract refuses shows
   "That's not a msgr linking code" and sends nothing.
3. **Phone** `POST /v1/devices/link-code` → `{"linkCode": "…"}` (primary only, 10 minutes, one use). A 409 shows
   "You've reached the limit of 5 devices" and nothing is relayed. (MSGR-7.1-SERVER enforces the 5-device cap when
   the code is SPENT, as 409 `DEVICE_LIMIT` on `PUT /v1/devices/link`; the phone also disables Link new device at 5.)
4. **Phone** builds the plaintext, seals it (below) and sends `PUT /v1/provisioning/{address}` (device auth). The
   server relays it as the socket's next frame and closes the socket; 404 means nothing waits at that address.
5. **New device** opens the envelope, takes `aci` and `identityKeyPair`, and spends `linkCode` on `PUT
   /v1/devices/link` `{linkCode, registrationId, device: {name, password}}` → `{aci, deviceId}`.
6. **Phone** polls `GET /v1/devices` every 2 s for 60 s; when a device it did not list before appears it shows
   "Linked: <name>", otherwise "The other device didn't finish linking".

## QR code

```
msgr://link?address=<provisioning address>&key=<unpadded base64url of the new device's 33-byte public key>
```

The key is libsignal's serialized Curve25519 public key: `0x05` followed by the 32-byte X25519 key. The phone refuses
another scheme or host, a path, a missing or repeated parameter, an empty value, anything that is not unpadded
base64url (`[A-Za-z0-9_-]`), and a key that is not 33 bytes or does not start with `0x05` (pinned by
`Tests/MsgrCoreTests/LinkingQRPayloadTests.swift`).

## Envelope

1. The phone generates an ephemeral libsignal key pair (`PrivateKey.generate()`).
2. `agreement` = X25519(ephemeral private key, scanned public key) (libsignal `keyAgreement`).
3. `key` = HKDF-SHA256(input: `agreement`, salt: empty, info: `msgr-provisioning`, 32 bytes) (libsignal `hkdf`).
4. AES-256-GCM (CryptoKit) with `key`, a random 12-byte nonce and NO associated data.

Plaintext — UTF-8 JSON, exactly these keys in this order, no whitespace, `/` not escaped:

```
{"v":1,"aci":"<lowercase aci>","identityKeyPair":"<base64 of IdentityKeyPair.serialize()>","linkCode":"<code>"}
```

`"profileKey":"<base64 of 32 bytes>"` is appended last only when the phone has one: msgr-ios sends the account's
MSGR-2.9-IOS `local_profile` key (standard padded base64), and omits it while none is stored or it cannot be read; a
new device must not wait for it. The phone number is never included. The identity key
pair is read from the Keychain (through `MsgrSignalProtocolStore.identityKeyPair`) for this one call, sealed, and never
written anywhere else.

Body of `PUT /v1/provisioning/{address}` — at most 16 KiB (16 384 bytes) encoded; the client refuses a larger one
before sending, the server answers 413:

```
{"ephemeralPublicKey": "<base64 of 33 bytes>", "nonce": "<base64 of 12 bytes>", "ciphertext": "<base64 of ciphertext || 16-byte tag>"}
```

All three are standard base64 with padding (33 and 12 bytes need none).

## Test vector

Pinned by `Tests/MsgrProtocolTests/ProvisioningEnvelopeTests.swift` (ephemeral key and nonce injected):

| | |
| --- | --- |
| new-device private key | 32 bytes of `0x11` |
| new-device public key | `057b4e909bbe7ffe44c465a220037d608ee35897d31ef972f07f74892cb0f73f13` |
| phone ephemeral private key | 32 bytes of `0x22` |
| phone ephemeral public key | `050faa684ed28867b97f4a6a2dee5df8ce974e76b7018e3f22a1c4cf2678570f20` |
| agreement | `9e004098efc091d4ec2663b4e9f5cfd4d7064571690b4bea97ab146ab9f35056` |
| derived key | `08489c751487ad0ec94ad835023fc2b829745f33b873744b608a2f386b52074d` |
| nonce | 12 bytes of `0x33` |
| plaintext | `{"v":1,"aci":"00000000-0000-4000-8000-000000000001","identityKeyPair":"AA==","linkCode":"L"}` |

Ciphertext followed by its tag, base64:

```
TFiOLI2U4YlKXN4bv5rD44oJNdIdDlk0KtplAE8iwJRkWVOBPjbNojHw2P5B0mQzpj9rno9k6oFDps+R61t7qMOpP4mdcqgzbFmviXkIkzO+FS9+isNvb2WpL7BE5ytwQsUBCkULV7Xl3r87
```

## New device (MSGR-32.2-IOS)

msgr-ios is also a NEW device: an iPad is always a linked device of the account on the phone (`AccountMode`, the
one file allowed to read the device idiom), so its fresh install shows "Link this iPad to your phone" instead of
registration or backup restore. It mirrors msgr-desktop's MSGR-12.6-DESKTOP and adds no field.

1. `ProvisioningSocket` (MsgrAPI) opens `WS /v1/provisioning/address` unauthenticated. The first frame must be exactly
   `{"address": "<22 base64url chars>"}`; the second, the phone's body, exactly the three canonical padded base64 fields
   (at most 16 KiB, a 12-byte nonce, a ciphertext longer than its tag). A 4408 close is the server's 10-minute timeout
   (`.expired`), any other close `.closed`, a dropped connection `.network`.
2. `NewDeviceProvisioner` (MsgrProtocol) holds ONE session: a `PrivateKey.generate()` pair in memory only, the address
   and its start time. The QR is `LinkingQRPayload.text(address:publicKey:)`. A session lives 10 minutes
   (`sessionLifetime`, the server's `PROVISIONING_TIMEOUT_MS`). "Show a new code" closes the socket (1000) and
   discards the pair and the address (`renew`): no failure, and the old address is refused.
3. `receive` refuses, in this order, with nothing delivered: an unknown or superseded address, a session at or past
   10 minutes, a session that already delivered (replay), an ephemeral key that is not 33 bytes or does not start
   with 0x05 (checked before libsignal parses it), a failed agreement / GCM tag, and an off-contract plaintext
   (`ProvisioningPlaintextValidator`: exactly `v`, `aci`, `identityKeyPair`, `linkCode` and an optional, never-null
   32-byte `profileKey`; `v` = 1, a UUID aci compared lowercased, an `identityKeyPair` LibSignalClient deserializes,
   a 43-character base64url `linkCode`). A delivered session is consumed and its private key dropped first.
4. `DeviceLinkExchange` (MsgrRegistration) sends `PUT /v1/devices/link` `{linkCode, registrationId, device: {name,
   password}}` (unauthenticated; a fresh registration id, a 32-byte password, the name sealed by `DeviceNameCipher`
   under the received identity). Nothing is stored before the answer is validated: its aci must equal the envelope's
   and its `deviceId` must be at least 2. 409 `DEVICE_LIMIT` reads "This account already has 5 linked devices";
   410 / 404 and a refused answer store nothing either.
5. Store order: the phone's profile key into `local_profile` (`ProfileStore.adoptLinkedProfileKey`, so the launch never
   mints a divergent one), then `CredentialStore.save` — identity key pair, registration id, device credential LAST. A
   failed credential write removes the profile key again. The link then reaches ready-for-initial-sync and hands the
   credential to the shell's ONE registration install, so prekeys (MSGR-4.4-IOS) and delivery (MSGR-4.7-IOS) run the
   phone's own code paths under the linked device id. A linked device (deviceId >= 2) skips onboarding's username
   claim, because the phone owns the username. MSGR-32.4-IOS applies the initial state and history.

contracts/msgr-32-2-ios.yaml records the three records it consumes (link-qr, provisioning-put, provisioning-plaintext;
producer MSGR-7.2-ANDROID); `scripts/device_link_contract_receipts.py` gates them into
docs/evidence/msgr-32-2-ios/contract-receipts.json. Pinned by NewDeviceProvisionerTests, DeviceLinkRouteTests,
DeviceLinkExchangeTests, DeviceLinkModelTests, DeviceLinkFlowTests, LinkedPreKeyUploadTests and IPadLinkUITests.

## Unlinking a linked iPad (MSGR-32.8-IOS)

Three things end a linked iPad's registration, and all three reach ONE coordinator (`DeviceUnlink`) and ONE wipe
(`DeviceWipe`); only a linked device is ever erased from there (account mode `.pad` and a device id of 2 or more — a phone
never is).

| Trigger | What the iPad sees | What it does |
|---|---|---|
| The server's unlink notice | the delivery socket closed with **4403** (msgr-server `CLOSE_UNLINKED`, sent by the phone's `DELETE /v1/devices/:id` and by the idle sweep) | erases at once: the server deleted the device row, so it is certain |
| The credential is rejected | a request that carried the device credential answered **401** (`CredentialRejectionSignal`, and the prekey upload's 401) | sends ONE probe, `GET /v1/devices`: 401 means revoked, so it erases; 403 `NOT_PRIMARY` (what every linked device gets) or 200 means the credential still works; a transport error or 5xx proves nothing. None of those erase |
| "Unlink this iPad" (Settings › Linked devices) | confirmed in "Unlink this iPad?" | `DELETE /v1/devices/{its own id}` FIRST; 204, 401 or 404 leave nothing to revoke and the erase follows; a transport error, 5xx or 403 erases nothing and says "Couldn't unlink this iPad. Try again." |

The server answers every auth failure with the same 401 body, so a bare 401 is never believed. 4409 (signed in elsewhere),
any other close code and a missed pong keep their reconnect behaviour and never erase.

Every path runs in the same order: every consumer of the database stops (`signOut`, the calls, the expiry jobs, the chat
list, the prekey setup), the database handle is dropped (`LaunchDatabase.retire`, never `MsgrDatabase.close`), `DeviceWipe`
runs, then the link screen (MSGR-32.2-IOS) is shown. The wipe writes a durable marker (`msgr.unlink-pending` in the App
Group root) BEFORE it deletes anything and removes it only when everything is gone, so an interrupted wipe finishes at the
next launch, before routing. It erases, in this order: the device credential (the iPad stops being registered), the
`dbKey` (the SQLCipher file is crypto-erased even if a later step fails), every other Keychain item in both access groups,
`msgr.sqlite` and its `-journal` / `-wal` / `-shm`, the `attachments/` directory (sealed files, outbox, decrypted temp), the
delivery lock, the camera's `msgr-camera` captures and the other plaintext scratch, the camera HD-default memo, the Privacy
cache, the decoded profile pictures and every delivered and pending notification. The appearance choice is a per-device
preference about the iPad, not the account, and is kept. Nothing logs a key, path or id. Pinned by DeviceWipeTests,
DeviceUnlinkNoticeTests, DeviceUnlinkRejectionTests, UnlinkThisIPadTests, MessageSocketUnlinkTests,
DeliveryCoordinatorUnlinkTests, CredentialRejectionTests, PreKeySetupUnlinkTests, LinkedDevicesThisDeviceTests and, against
the real Keychain, DeviceWipeKeychainTests.

## After linking: own-device sync

Once the account has more than one device, the phone also sends every text it sends to its OTHER devices as a
`sentSync` content document (docs/content-schema.md) in envelope type `sync`, one `PUT /v1/messages/{own aci}` after
the peer's batch. A receiver accepts a `sync` envelope only from its own aci and stores the wrapped text as an outgoing
message. The device list comes from `GET /v1/devices` (re-read at most every 5 minutes, and at once after the server
refuses the own-aci batch with 409 / 410, which earns exactly one retry).

## Manual check

`scripts/provisioning-peer.sh` plays the new device against a local msgr-server (docs/manual-tests.md,
"MSGR-7.3-IOS — link via the desktop-link mock").
