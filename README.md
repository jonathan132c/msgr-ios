# msgr-ios

The native iOS app for **msgr**, a Signal-style end-to-end-encrypted private messenger. Swift 6,
SwiftUI, Observation, Swift Concurrency; all message cryptography via LibSignalClient (the
`jonathan132c/libsignal-client-swift` wrapper, pinned `exact: "0.105.0"`); the local database is encrypted at rest
by SQLCipher (the `duckduckgo/GRDB.swift` fork, pinned `exact: "3.0.0"`).
No third-party UI frameworks. iPhone, iOS 17+.

## Layout

Swift packages, one per responsibility. Dependencies only point down.

| Package | Responsibility |
| --- | --- |
| `MsgrCore` | Pure value types and invariants (`BuildInfo`, `DeviceName`, `E164` + the `CallingCode` table, `PhoneNumberFormatter`, `VerificationCode`, `RegistrationLockPin`, `PrivacyPreferences` + `NumberVisibility` (MSGR-4.8-IOS), `TypingThrottle`, `SensitiveScreen`, `Nickname` + `Username` (MSGR-4.9-IOS: the server's nickname rule after case-folding, a two-digit discriminator 01–99); later the session and contact model). No dependencies. MSGR-2.9-IOS adds `ProfileName` (trimmed, never blank, 64 characters) / `ProfileAbout` (140), `FindByNumber` (Everyone / Nobody, separate from `NumberVisibility`), `E164(addressBook:defaultCallingCode:)` (`+`, `00` and trunk-`0` national numbers) and `DisplayNameRule` (profile name, else username, else nil — never an aci or a number). |
| `MsgrDesign` | Design tokens as Swift constants (plus `MsgrScreenTitle`, the one shared screen-title component): the `MsgrColor` palette (with the chat list's `avatarTints`), the `MsgrFont` family and face names (Bricolage Grotesque display, Hanken Grotesk body, JetBrains Mono mono) with the Dynamic Type helper `MsgrFont.scaled(_:size:)`, and `MsgrMetric` sizes. MSGR-4.8-IOS adds `MsgrWordmark` + `MsgrShieldView` (the opaque background + wordmark the app lock and the app-switcher shield draw) and `SecureContainer` (the secure-text-field layer host that makes a capture black, plus a shield while `UIScreen.isCaptured`), applied by `.msgrSensitiveScreen(_:)` while the `msgrBlockScreenshots` environment value is on. |
| `MsgrAPI` | The HTTP client for the server's `/v1` wire contract: `MsgrClient` (one authenticated, non-logging `URLSession` wrapper; HTTP Basic `<aci>.<deviceId>:<password>` on device-auth routes), the `Codable` wire types (ms-epoch `Int64` timestamps, base64 `Data`), typed `MsgrAPIError`, and the https-only `MSGR_BASE_URL` check. Live delivery (MSGR-4.7-IOS): `MessageSocket` (an actor over `URLSessionWebSocketTask` to `wss://…/v1/websocket` with the Basic credential in the upgrade; one frame at a time, `{"ack": guid}` only after the handler committed, reconnects at 1 s, 2 s, 4 s … 60 s ±20 % reset by a handled frame, close code 4409 terminal, its own ping every 30 s) and `ReconnectBackoff`. `UsernameManager` (MSGR-4.9-IOS): reserve, confirm with one automatic re-reserve on 410, delete, and lookup by the lowercase hex SHA-256 of the canonical name (CryptoKit), never the name. Depends on `MsgrCore` only; no logging (`no_logging_in_api`). MSGR-2.9-IOS adds the profile routes (`PUT /profile`, `GET /profile/{aci}` with 404 as nil, `POST /profile/avatar/upload-url`), the object-store avatar PUT / GET with NO `Authorization` header (https only), `PUT /accounts/discoverability {byNumber}`, and `DiscoveryManager` (an actor: `GET /discovery/pepper`, then HMAC-SHA256 number hashes — a CryptoKit lookup digest — in de-duplicated batches of at most 1,000, paced to the server's two lookups per sliding minute, 429 waited out, at most 20,000 hashes a run). |
| `MsgrSecurity` | The Keychain: `MsgrKeychain` (SecItem generic passwords), the `KeychainStoring` protocol it shares with `InMemoryKeychain`, and the `KeychainItem` account names and byte formats. MSGR-4.8-IOS adds the app lock (`AppLockController`: locks on launch when enabled and on a foreground after more than 30 s in the background, `lockedAt` in memory only; turning it off needs a successful evaluation; `DeviceOwnerAuthenticating` with the `LAContext` `.deviceOwnerAuthentication` implementation under `#if canImport(LocalAuthentication)`) and `AppSwitcherShieldController` (shield added on will-resign-active, removed on did-become-active). Foundation + Security (+ LocalAuthentication where available) only. |
| `MsgrRegistration` | Registration as pure logic: `RegistrationMachine` (number → code → `POST /registration`, the registration-lock PIN detour, resend countdowns), LibSignalClient key generation, `DeviceNameCipher`, and `CredentialStore` (the atomic Keychain write and launch routing). Depends on `MsgrCore`, `MsgrAPI`, `MsgrSecurity` and LibSignalClient. No SwiftUI. |
| `MsgrStorage` | Encrypted local storage: `MsgrDatabase` (`Application Support/msgr.sqlite` under SQLCipher, keyed from the Keychain `dbKey`, forward-only GRDB migrations for the protocol stores, conversations and messages) and `MsgrSignalProtocolStore` (LibSignalClient's identity, session, prekey, signed-prekey, Kyber-prekey and sender-key stores over those tables, records kept as `serialize()` bytes, a changed identity untrusted for sending until re-trusted). `ConversationStore` (MSGR-4.5-IOS) is the chat list's API over the same queue: folders, the pinned Note to Self, direct conversations by aci, message inserts (a trigger keeps `last_message_at` current), and a live `chatList` stream with unread / folder filters and an escaped local search; message requests are counted, never listed. `MessageStore` (MSGR-4.6-IOS) is the conversation's API: pending → sent outgoing rows, forward-only delivered / read status from receipts, the one-transaction `apply` of a decrypted envelope with its guid in `processed_envelopes` (a replay is a no-op), the peer's typing state, Unsupported system rows for unknown content kinds, read state, and a live `conversation` stream that carries no aci. MSGR-4.7-IOS adds the `v6_undecryptable` migration (a `messages` rebuild keeping rowids, indexes and the bump trigger) and Undecryptable system rows, `markProcessed` for poison envelopes, the notification title read, and `archiveSessions(forName:)` for Reset secure session. Depends on `MsgrSecurity`, GRDB (with SQLCipher) and LibSignalClient. No SwiftUI, no logging. MSGR-4.8-IOS adds `PreferencesStore` (the v7 one-row `preferences` table, read and written as MsgrCore's `PrivacyPreferences`; the registration-lock PIN is never a column, only its server-confirmed On/Off). MSGR-4.9-IOS adds `v8_username` (a nullable `preferences.username`) with `readUsername` / `writeUsername`; `write` became an `ON CONFLICT` upsert so a Privacy switch never clears the username. MSGR-2.7-IOS adds safety numbers: `SafetyNumberStore` (LibSignalClient's `NumericFingerprintGenerator`, 5200 iterations, version 2, each aci's 16 UUID bytes as the identifier — `docs/safety-numbers.md`; scan comparison through `ScannableFingerprint.compare`, never writing; the Mark as verified flag over every device row), the `v8_identity_change` migration, and `saveIdentity` recording a changed key as `changedUnverified` with an `identityChanged` system row in the same transaction. MSGR-2.9-IOS adds `v9_profiles` (the one-row `local_profile` with the account's 32-byte profile key — created by `ProfileStore.ensureLocalProfileKey` with `INSERT OR IGNORE`, never replaced — `peer_profiles` with shared keys, decrypted fields, the conversation's username and the fetch backoff, and `preferences.find_by_number` / `discoverability_synced`) and `v9_discovery` (`discovered_contacts`: number hashes and acis only). `PeerProfileStore` retitles the direct conversation in the same transaction as every name change (`DisplayNameRule`; nothing known leaves the title alone), `MessageStore.apply` learns a text's profile key in the message's own transaction, and `ConversationStore.openOrCreateDirectConversation(aci:knownUsername:)` remembers the looked-up username. |
| `MsgrProtocol` | The protocol lifecycle over the stores and the client: `PreKeyManager` (an actor) generates, stores and uploads the initial batch (100 one-time EC, 100 one-time Kyber-1024, one signed prekey, one last-resort Kyber record, all signed by the identity key), rotates the signed prekey and last-resort record every 48 h, refills a server pool below 10 up to 100, retries on a 1 s … 60 s backoff, and prunes stale records after 30 days. Ids come from a persisted monotonic counter advanced before generation. Kyber keys travel as the raw 1568 bytes (`KyberWireKey`), signed over `0x08 ‖ key`. The message path (MSGR-4.6-IOS): the canonical `ContentDocument` (`docs/content-schema.md`) zero-padded to the next 160 bytes (`ContentPadding`), `MessageSender` (sessions from `GET /keys`, `signalEncrypt` per device, `PUT /messages` with one retry after a 409 / 410, receipts and typing gated on `PrivacyPreferences`), `EnvelopeProcessor` (`signalDecryptPreKey` / `signalDecrypt`, then one `MessageStore.apply` transaction, then a delivery receipt) and `ReadReceiptCoordinator` (one read receipt per sender for every unread timestamp). Live delivery (MSGR-4.7-IOS): `DeliveryCoordinator` (an actor) feeds the websocket and the `GET /messages` → process → `DELETE /messages/{guid}` drain through one FIFO gate, acks only after commit, records an undecryptable envelope as an Undecryptable row and acks it, and drains on every connect; `MessageSender.resetSecureSession`. MSGR-2.7-IOS: a changed key first seen in a fetched bundle is recorded (`saveIdentity`, the change notice) before `.untrustedIdentity` is thrown — never trusted by being recorded. Depends on `MsgrCore`, `MsgrStorage`, `MsgrAPI`, `MsgrSecurity` and LibSignalClient. No SwiftUI, no logging. MSGR-2.9-IOS adds `ProfileCipher` (LibSignalClient HKDF-SHA256 per field + AES-256-GCM, 128 / 512-byte padding buckets, `docs/profile-cipher.md` vectors), `ProfileManager` (seal, upload the avatar to the presigned URL, `PUT /profile`, owed until a 2xx) and `ProfileRefresher` (fetch only with a shared key, decrypt, record; 1 s … 60 s backoff on transient failures; never overlapping). Every outgoing TEXT carries the profile key (`text.profileKey` in `docs/content-schema.md`; never receipts or typing), and `DeliveryCoordinator` runs `refreshPending` after each stored text and full drain, outside the FIFO gate. |
| `MsgrChatsFeature` | The Chats tab (MSGR-4.5-IOS): `ChatListModel` (`@Observable`, observing `ConversationStore.chatList`, GRDB `ValueObservation` inside MsgrStorage), the pure `ChatRowPresenter` (names, initials, stable tints, time labels, previews, VoiceOver labels), `ChatListStyle` (every visual value, mapped to MsgrDesign tokens), the chat list views laid out as `design/msgr/Main.dc.html`, and the New message / New folder sheets. The store opens off the main actor, search keystrokes are debounced (250 ms) and the list is registered as the sensitive `.chatList` screen, since its previews are decrypted text (MSGR-11.13-IOS). Depends on `MsgrCore`, `MsgrDesign` and `MsgrStorage` only — no `MsgrAPI` (search is local), no GRDB, no LibSignalClient. MSGR-2.9-IOS: New message remembers the looked-up username as the conversation's fallback name, and offers Find contacts (`FindContactsModel` / `FindContactsView` over the `ContactDiscovering` seam): the Contacts prompt only after Continue, Open Settings when denied or restricted, limited access read as such. |
| `MsgrConversationFeature` | The conversation screen (MSGR-4.6-IOS): `ConversationModel` (`@Observable`, observing `MessageStore.conversation`; reports the conversation viewed while on screen and active, drives the typing throttle, swipe-to-quote and send), the pure `ConversationPresenter` (times, `· Sent / · Delivered / · Read` status lines, quote authors, `Mara is typing`), `ConversationStyle` (every visual value, mapped to MsgrDesign tokens), the header / bubble / composer views laid out as `design/msgr/Conversation.dc.html`, and the `ConversationMessaging` seam the shell fills with MsgrProtocol. Registered as the sensitive `.conversation` screen for MSGR-4.8-IOS's capture blocking. MSGR-2.7-IOS adds Verify safety number (`SafetyNumberModel`, `SafetyNumberView`: 12 groups of 5 digits in JetBrains Mono, a CoreImage QR code, an iOS-only AVFoundation QR scanner, match / mismatch, the Mark as verified toggle) reached from the header, the `SafetyNumberVerifying` seam the shell fills, and the blocked composer ("Your safety number with X has changed" + Accept new safety number). Depends on `MsgrCore`, `MsgrDesign` and `MsgrStorage` only — no `MsgrAPI`, `MsgrProtocol`, GRDB or LibSignalClient; no logging (`no_logging_in_conversation`). MSGR-2.9-IOS: opening a conversation asks the shell (`ConversationMessaging.conversationOpened`) to refresh a stale peer profile. |
| `MsgrSettingsFeature` | The Privacy screen (MSGR-4.8-IOS): `PrivacySettingsModel` (`@Observable`; saves every toggle through the `PrivacyPreferencesStoring` seam, App lock through the shell's lock, Registration lock PIN through `RegistrationLockSetting` = `PUT` / `DELETE /v1/accounts/registration-lock` via `ClientRegistrationLock`), the pure `PrivacyRowPresenter` (four sections, twelve rows, the artboard's labels and order), `PrivacySettingsStyle` (every visual value, mapped to MsgrDesign tokens), the rows, the artboard's switch and the PIN sheet (two `SecureField`s, never stored), laid out as `design/msgr/Privacy.dc.html`. MSGR-4.9-IOS adds the Username screen (`UsernameModel` over MsgrAPI's `UsernameManaging`, `UsernameStyle`, `UsernameView` laid out as `design/msgr/Username.dc.html`, the Core Image QR code at correction level M, Copy with a 60 s local-only pasteboard item, Share link through `UIActivityViewController`), registered as the sensitive `.usernameQR` screen. Depends on `MsgrCore`, `MsgrDesign`, `MsgrAPI` and `MsgrSecurity`. MSGR-2.9-IOS: Who can find me by number is interactive (saved locally, sent through `DiscoverabilitySetting` / `ClientDiscoverability`, synced only after a 2xx); the Profile screen (`ProfileModel` / `ProfileView` over the `ProfileEditing` seam; a picked photo is stored as a 512 px metadata-free JPEG via `AvatarImage`); the Notifications screen (`NotificationSetupModel` / `NotificationSetupView` over the `NotificationAuthorizing` seam: the prompt only while undetermined, Open Settings when denied, the real status re-read on every appear). |
| `MsgrAppShell` | The app shell: `ShellView` (the launch router: registration while no device credential exists, else `MainTabView` with the four tabs Chats, Calls, Stories, Settings), the registration screens, the prekey setup (`PreKeySetupModel`: the initial upload before the tabs show, `rotateIfNeeded` on every foreground, the non-blocking "Finishing setup…" banner and the Re-register screen), the Chats tab's navigation stack (a chat row pushes the conversation screen with the tab bar hidden), `LiveConversationMessaging` (the conversation screen's sends over `MessageSender` / `ReadReceiptCoordinator`), `LiveSafetyNumbers` (the Verify screen over `SafetyNumberStore`, holding this device's aci), live delivery (`DeliveryModel` over `DeliveryCoordinator`: connect on foreground, disconnect 10 s after background, the "Signed in elsewhere" banner on 4409; `MsgrAppDelegate` for the APNs token and content-available wakes; `LocalMessageNotifier` posting "New message" under the sender's name, never the body), and the composition root (`AppEnvironment`). Never imports LibSignalClient. MSGR-2.9-IOS: `ProfileHub` (one profile key per account, created at every registered launch; the shared `ProfileManager` / `ProfileRefresher` / `DiscoverabilitySync`), `LiveProfileEditor`, `LiveContactDiscovery` over `LiveContactsNumberSource` (Contacts: names in memory only), `LiveNotificationAuthorizer`, Settings rows for Profile and Notifications, and `DeliveryModel`'s bounded push-token retry, foreground profile lifecycle and ≤ 2 s wait for an untitled notification's profile. |
| `App/` | `MsgrApp.swift`, the thin `@main` entry, and `Fonts/` (the OFL font files + licences, registered under `UIAppFonts`); the Xcode project is generated from `project.yml` (`make xcodeproj`) and never committed. |
| `Tests/` | `swift test` suites: `MsgrAppShellTests` (prekey setup initialization, failure state and retry recovery), `MsgrCoreTests`, `MsgrAPITests`, `MsgrSecurityTests`, `MsgrRegistrationTests` (the machine over a route-scripted `URLProtocol` stub and an in-memory keychain), `MsgrStorageTests` (the encrypted database on a temp path with an in-memory keychain, and a two-party LibSignalClient session over two stores), `MsgrChatsFeatureTests` (`ChatListModel` over a real encrypted temp database seeded with the artboard fixture: order, filters, offline search, a background insert observed within 1 s; the row presenter and the style tokens), `MsgrProtocolTests` (`PreKeyManager` against a route-scripted stub server with an injected clock and backoff sleeper; two in-process identities exchanging real ciphertext through captured `PUT /messages` bodies: the round trip to delivered, replay idempotency, the 409 / 410 retry, 160-byte padding, the `docs/content-schema.md` vectors, read receipts off / on; `LiveBundleVerificationTests` runs only with `MSGR_LIVE_BUNDLE` set), `MsgrSettingsFeatureTests` (the Privacy model over in-memory doubles, the row presenter, the registration-lock row over a stubbed `URLProtocol`), `MsgrConversationFeatureTests` (`ConversationModel` over the seeded Conversation artboard with a recording messaging fake, a hand-moved clock and a hand-released sleeper; the presenter and the style tokens; the blocked send, Accept and the badge over a real identity change; the Verify screen model and the QR round trip through `CIDetector`). MSGR-2.7-IOS also adds the pinned safety-number vector and upstream libsignal's version-2 vector (`SafetyNumberTests`), identity verification and the v8 migration (`MsgrStorageTests`), and a re-registered peer on the receive and bundle paths (`SafetyNumberChangeTests`). |
| `AppTests/`, `UITests/` | App-hosted font and real-Keychain attribute tests and simulator UI tests; targets defined only in `project.yml` (`make uitest`), never in `Package.swift`, so `swift test` stays simulator-free. |

Every package also builds for macOS, so `swift build` / `swift test` run on any Mac with no simulator. The
LibSignalClient xcframework carries macOS arm64, iOS and iOS-simulator slices only, so `swift test` needs an
Apple-silicon Mac (CI's `macos-latest` is one). Manual end-to-end steps live in `docs/manual-tests.md`; the content
document both clients encrypt (shapes, canonical bytes, padding, JSON vectors) is `docs/content-schema.md`.

## The gate

```
make gate
```

That is THE gate: `swift build`, `swift test`, `swiftlint lint --strict`, `swiftformat --lint .`, then
`make plist-check` (regenerates `App/Info.plist` and asserts no `NSAllowsArbitraryLoads` / exception domains
and an `https://` `MSGR_BASE_URL`, plus the orientation list and build-number key the TestFlight upload
needs). Locally an absent tool is skipped, never failed — but a present tool's
failure fails the gate. CI (`.github/workflows/claude-quality-gate.yml`, `macos-latest`) runs
`swift build && swift test` and installs the tools so the lint, format and plist legs are required there.
`make uitest` runs the app-hosted and UI tests on an iOS 17 simulator (`SIMULATOR="iPhone 15" IOS_VERSION=17.5`
by default; install the runtime with `xcodebuild -downloadPlatform iOS -buildVersion 17.5`, or override both); it
is the gate's last leg and is never skipped — the shell and screen criteria live only there. `make format` rewrites
in place; `make xcodeproj` regenerates `Msgr.xcodeproj`.

The app's server root is the `MSGR_BASE_URL` build setting (project.yml), surfaced through Info.plist; a
non-`https` value is a fatal error at launch naming the key.

## Security posture

- All message content is end-to-end encrypted by LibSignalClient on the device; the server only ever
  sees ciphertext and routing metadata.
- Device credentials (identity keys, registration, auth tokens) live only in the Keychain with the
  `ThisDeviceOnly` accessibility class — never in UserDefaults, never in iCloud backups.
- Every Keychain item is written with `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`,
  `kSecAttrSynchronizable = false` and the data-protection keychain, re-asserted on every write (delete then add).
- Registration stores `identityKeyPair`, `registrationId` and `deviceCredential` all or none, the credential
  LAST as the commit marker; a credential without its keys is treated as corrupt, deleted, and registration restarts.
- The registration-lock PIN lives in memory only (a `SecureField`, cleared on submit) and is never a Keychain item.
- The phone number, verification code and PIN never reach a log: `MsgrSecurity`, `MsgrRegistration` and the
  registration screens have no logging call, enforced by the `no_logging_of_secrets` SwiftLint rule (proved red by
  `scripts/lint-selftest.sh`), and their values' `description`s are redacted.
- The UI-test launch arguments (`-msgr-ui-test-keychain`, `-msgr-ui-test-chats`) are compiled only into DEBUG
  builds; a UI-test launch opens a throwaway encrypted database in a temporary directory, never the real `msgr.sqlite`.
- The chat list shows plaintext previews read only from the encrypted store; a row never shows a phone number or an
  aci, and search runs locally (MsgrChatsFeature does not link MsgrAPI). The app-switcher shield (MSGR-4.8-IOS) keeps
  the chat list out of the multitasking snapshot.
- Every message, receipt and typing indicator leaves the device only as LibSignalClient ciphertext of a padded content
  document (`docs/content-schema.md`); a changed, unverified identity is refused for sending, never auto-trusted. The
  conversation screen never receives an aci, its composer sets `textContentType(.none)`, and MsgrConversationFeature
  has no logging call (`no_logging_in_conversation`, proved red by `scripts/lint-selftest.sh`). It is registered as a
  sensitive screen and, while Block screenshots is on (the default), hosted in a `SecureContainer`, so a screenshot or
  recording is black where the conversation is (MSGR-4.8-IOS).
- Privacy (MSGR-4.8-IOS): read receipts and typing indicators obey the persisted `PrivacyPreferences` (incoming ones
  are still shown); App lock (opt-in) asks for device-owner authentication on launch and after more than 30 s in the
  background, and turning it off needs a successful evaluation; an opaque shield covers the window whenever the app
  resigns active, independent of the lock; the registration-lock PIN is entered twice, sent once, and never stored —
  only the server-confirmed On/Off is.
- The local database is encrypted at rest with a key held in the Keychain: SQLCipher keyed from the 32-byte `dbKey`
  (created once with `SecRandomCopyBytes`), `cipher_memory_security` on, and on iOS the file is
  `completeUntilFirstUserAuthentication`. A missing `dbKey` with an existing `msgr.sqlite` is the fatal
  `MsgrStorageError.keyMissingForExistingDatabase`, never a silent re-create. `MsgrStorage` has no logging call
  (`no_logging_in_storage`, proved red by `scripts/lint-selftest.sh`).
- Prekey private keys are stored only as LibSignalClient `serialize()` bytes in the encrypted database; the identity
  key pair is read from the Keychain on every use, never cached. `MsgrProtocol` has no logging call
  (`no_logging_in_protocol`, proved red by `scripts/lint-selftest.sh`).
- Live delivery (MSGR-4.7-IOS) acks an envelope (`{"ack"}` / `DELETE /messages/{guid}`) only after its processing
  committed; a transient storage failure is never acked. The APNs push is content-free (`content-available`) and the
  local notification carries the sender's name and "New message" only — never the body. The push token, websocket
  frames, acis and ciphertext never reach a log: `MsgrAPI` has no logging call (`no_logging_in_api`, proved red by
  `scripts/lint-selftest.sh`). A UI-test launch builds no delivery (no socket, no push registration).
- Safety numbers (MSGR-2.7-IOS): the 60 digits and the QR payload come only from LibSignalClient's fingerprint over
  the stored identity keys (`docs/safety-numbers.md`). A changed identity key always records a "safety number
  changed" notice, clears the verified flag and blocks sending until the user accepts it; accepting is not
  verifying. A scan only compares and never marks verified. The QR scanner keeps no frame and logs nothing, and the
  Verify screen is registered as the sensitive `.conversation` screen.
- Private profiles (MSGR-2.9-IOS): the profile is end-to-end encrypted with the account's own 32-byte key through
  LibSignalClient (`docs/profile-cipher.md`); the server stores only ciphertext, the key is shared only inside
  encrypted texts, and a profile never carries a phone number. Contact discovery uploads only HMAC hashes of numbers
  and stores only hashes and acis; Contacts is asked for only from Find contacts, never at launch. Notification
  permission is requested only while undetermined, and the Keychain accessibility class is unchanged.
- Screenshots and screen recording are blocked on sensitive screens (the chat list, conversations, linking, recovery).

Anything that weakens one of these is a security review, not a code review.

## Notification delivery evidence (MSGR-2.9-IOS)

Visible delivery on a TestFlight iPhone through production APNs is a device-only result, so `swift test` and
`make uitest` cannot prove it. The record is in `docs/manual-tests.md` ("TestFlight + production APNs, backgrounded
past the socket grace"). It has one row each for device/build, authorization state, gateway environment, seconds
backgrounded, banner shown, resolved title with a `New message` body, and opening the existing conversation exactly
once. **No device run is recorded yet, so every row reads `UNVERIFIED`.** An APNs `200` is not counted as proof of a
banner.

The same file records **locked**, **terminated** and **force-quit** as three separate rows, each `UNVERIFIED`. Their
expected behaviour, and the delivery limitations this ticket leaves in place, are spelled out there:

- the Keychain stays `WhenUnlockedThisDeviceOnly`, so a locked phone shows no banner;
- content-available pushes are throttled by iOS and never guaranteed;
- a force-quit app receives none.

Lifting any of these needs a follow-up: a Notification Service Extension with a visible-alert payload from
msgr-server, which also needs a security review. This ticket does not implement it.

No test passes by mocking the permission away. The Notifications screen and the first-foreground request both use
`AppEnvironment.makeNotificationAuthorizer()`, which is the live `UNUserNotificationCenter` on iOS, even in a UI-test
launch. `UITests/MsgrUITests/NotificationSetupUITests.swift` accepts the REAL system prompt on SpringBoard. Only the
unit tests of the model's state machine use a scripted authorizer.

## Licence

msgr links LibSignalClient, which is AGPL-3.0-only, so the combined work is distributed under AGPL-3.0. msgr has
its own branding; the Signal name and marks are not used.
