# msgr-ios

The native iOS (iPhone, iOS 17+) SwiftUI client for msgr, a Signal-style end-to-end-encrypted private messenger, built as a downward-only SwiftPM module stack (MsgrCore <- {MsgrDesign, MsgrAPI, MsgrSecurity} <- {MsgrRegistration, MsgrStorage} <- {MsgrProtocol, MsgrChatsFeature, MsgrConversationFeature} <- MsgrAppShell) with a thin xcodegen-generated app target; registration (MSGR-4.2-IOS) links LibSignalClient for key generation, MsgrStorage (MSGR-4.3-IOS) holds the LibSignalClient protocol stores in a SQLCipher-encrypted database, MsgrProtocol (MSGR-4.4-IOS) publishes and rotates the device's prekeys, MsgrChatsFeature (MSGR-4.5-IOS) is the Chats tab over that encrypted store, MSGR-4.6-IOS adds encrypted 1:1 send/receive (MsgrProtocol's MessageSender / EnvelopeProcessor) and the conversation screen (MsgrConversationFeature), and MSGR-4.7-IOS adds live delivery (MsgrAPI's MessageSocket, MsgrProtocol's DeliveryCoordinator, MsgrAppShell's DeliveryModel + APNs app delegate + local notifier).

## Project Layout
```
msgr-ios/
├── Package.swift            # SwiftPM manifest: MsgrCore, MsgrDesign, MsgrAPI, MsgrSecurity, MsgrRegistration, MsgrStorage, MsgrProtocol, MsgrChatsFeature, MsgrConversationFeature, MsgrAppShell libraries + their test targets; LibSignalClient pinned exact 0.105.0, duckduckgo/GRDB.swift (GRDB + SQLCipher) exact 3.0.0; encodes the downward-only dependency graph
├── Package.resolved         # committed; CI's .build cache key hashes it
├── project.yml              # xcodegen manifest: app target (bundle id com.jonathanecole.msgr, iOS 17, Swift 6 strict concurrency, Info.plist keys, UIAppFonts, MSGR_BASE_URL) + MsgrAppTests/MsgrUITests
├── Makefile                 # build/test/lint/format/xcodeproj targets; `make gate` is THE gate
├── .swiftlint.yml           # SwiftLint rules (strict, force_unwrapping, line length 120/140, no_logging_of_secrets, no_logging_in_storage, no_logging_in_protocol, no_logging_in_conversation and no_logging_in_api custom rules)
├── .swiftformat             # SwiftFormat rules (Swift 6.0, indent 4, maxwidth 120, header strip)
├── .gitignore               # ignores .build, generated *.xcodeproj, App/Info.plist, App/Msgr.entitlements
├── App/                     # thin @main entry (MsgrApp.swift) that only shows ShellView and adapts MsgrAppDelegate; Fonts/ (OFL faces + licences); Info.plist and Msgr.entitlements are generated
├── AppTests/, UITests/      # app-hosted font + real-Keychain attribute tests, simulator UI tests (project.yml only; `make uitest`)
├── scripts/                 # check_info_plist.sh (ATS / MSGR_BASE_URL / TestFlight-upload-key assertion), lint-selftest.sh (proves force_cast, no_logging_of_secrets, no_logging_in_storage, no_logging_in_protocol, no_logging_in_conversation and no_logging_in_api go red)
├── Sources/
│   ├── MsgrCore/            # pure value types and invariants (BuildInfo, DeviceName, E164/CallingCode, PhoneNumberFormatter, VerificationCode, RegistrationLockPin, PrivacyPreferences, TypingThrottle, SensitiveScreen, AvatarMonogram); no dependencies
│   ├── MsgrDesign/          # design tokens: MsgrColor palette (hex source of truth) + avatarTints, MsgrFont names + scaled(_:size:), MsgrMetric sizes; MsgrScreenTitle (the one shared h1 component); the msgrSensitiveScreen(_:) registration modifier
│   ├── MsgrAPI/             # MsgrClient (non-logging URLSession wrapper, webSocketRequest), wire Codable types (+ SocketAck), MsgrAPIError, MsgrBaseURL; MessageSocket (live-delivery websocket actor) + WebSocketTransport (URLSessionWebSocketConnector) + ReconnectBackoff
│   ├── MsgrSecurity/        # MsgrKeychain (SecItem, WhenUnlockedThisDeviceOnly, non-synchronizable), KeychainStoring, InMemoryKeychain, KeychainItem
│   ├── MsgrRegistration/    # RegistrationMachine, RegistrationState/Failure, LibSignalClient key material, DeviceNameCipher, CredentialStore (atomic write, launch state)
│   ├── MsgrStorage/         # MsgrDatabase (SQLCipher msgr.sqlite keyed from Keychain dbKey, one DatabaseQueue), MsgrMigrations (forward-only; v6 rebuilds messages for the 'undecryptable' system_type), MsgrSignalProtocolStore (LibSignalClient's six stores), PreKeyState (prekey_state row, id counter), IdentityTrust, ConversationStore + ChatListSnapshot (chat list reads/writes, folders, live ValueObservation stream), MessageStore + ConversationSnapshot (outgoing status, one-transaction envelope apply with processed_envelopes, Unsupported / Undecryptable system rows, markProcessed, notificationTitle, typing, read state, live conversation stream), archiveSessions(forName:), MsgrStorageError
│   ├── MsgrProtocol/        # PreKeyManager (initial batch, 48 h rotation, pool refill, prune), PreKeyFailure, KyberWireKey (1568-byte wire form), UploadBackoff, PreKeyClock; ContentDocument + ContentPadding (docs/content-schema.md), MessageSender (+ WireBundle, MessageSendFailure, resetSecureSession), EnvelopeProcessor, ReadReceiptCoordinator, DeliveryCoordinator (socket + GET /messages drain through one FIFO gate, DeliveryFailure)
│   ├── MsgrChatsFeature/    # the Chats tab: ChatListModel (@Observable), ChatRowPresenter, ChatListStyle (every visual value -> MsgrDesign tokens), ChatListView/ConversationRowView, NewMessageSheet, NewFolderSheet, DEBUG-only ChatListFixture
│   ├── MsgrConversationFeature/ # the conversation screen: ConversationModel (@Observable), ConversationPresenter, ConversationStyle (every visual value -> MsgrDesign tokens), ConversationView/Header/MessageBubbleView/ComposerView, the ConversationMessaging seam, DEBUG-only ConversationFixture
│   └── MsgrAppShell/        # ShellView (launch router), MainTabView (four tabs), Registration/ screens, tab screens (ChatsView's NavigationStack to the conversation, Settings + Privacy row, placeholders), LiveConversationMessaging, PreKeySetupModel + FinishingSetupBanner/SignedInElsewhereBanner/ReregisterRequiredView, DeliveryModel + DeliveryHub (live delivery), MsgrAppDelegate (UIKit only: APNs token, content-available wake), LocalMessageNotifier (iOS only), AppEnvironment + LaunchDatabase (the one shared database), DEBUG-only UITestLaunchMode
├── Tests/
│   ├── MsgrCoreTests/       # XCTest suites for MsgrCore (BuildInfo, DeviceName, E164, PhoneNumberFormatter, SecretValue, PrivacyPreferences, TypingThrottle, AvatarMonogram)
│   ├── MsgrAPITests/        # XCTest suites for MsgrAPI over a stubbed URLProtocol (auth, error mapping, wire types, base URL); MessageSocket over a real URLSessionWebSocketTask against FakeWebSocketServer (NWListener on 127.0.0.1) + scripted connections; ReconnectBackoff
│   ├── MsgrSecurityTests/   # Keychain query attributes, InMemoryKeychain contract
│   ├── MsgrRegistrationTests/ # the machine over RouteStubURLProtocol (per-route FIFO), credential store atomicity, resend, cipher
│   ├── MsgrStorageTests/    # encrypted database (migrations, ciphertext on disk, dbKey lifecycle), store round trips + identity trust + Kyber usage, prekey_state, two-party session round trip, ConversationStore (ordering, filters, escaped search, trigger, observation), MessageStore (v5 and v6 upgrades, apply per content kind incl. undecryptable, markProcessed, notificationTitle, guid rollback, forward-only status, quotes, observation, active sessions / archive / archiveSessions)
│   ├── MsgrChatsFeatureTests/ # ChatListModel over a real encrypted temp database + the artboard fixture (order, filters, offline search, background insert), ChatRowPresenter, ChatListStyle token values
│   ├── MsgrProtocolTests/   # PreKeyManager over RouteStubURLProtocol (with a credential) + an injected clock and sleeper: upload shape/signatures, rotation, refill, crash re-run, backoff, wire-bundle sessions; two-identity message round trip, replay, 409/410 retry, padding, content-schema vectors, read-receipt preference; DeliveryCoordinator (socket acks after commit over FakeWebSocketServer, paged drain, cross-path idempotence, poison envelopes), Undecryptable processing, Reset secure session; env-gated LiveBundleVerificationTests
│   └── MsgrConversationFeatureTests/ # ConversationModel over the seeded Conversation artboard + a recording messaging fake, manual clock and sleeper; presenter; style tokens
└── docs/
    ├── content-schema.md    # the v1 content document both clients encrypt: shapes, canonical encoding, 160-byte padding, JSON vectors (pinned by ContentDocumentVectorTests)
    ├── manual-tests.md      # manual end-to-end steps (register against a local msgr-server, the storage print lint rule, live prekey upload, two-device text round trip, APNs sandbox wake)
    └── signal-blueprint.md  # Signal features/algorithms/protocol build guide used as the build reference
```

## Code Conventions
- One SwiftPM library target per responsibility, named Msgr<Area>; each new package documents its responsibility in Package.swift and README.
- Namespaces as caseless `public enum` holding `public static let` constants (BuildInfo, MsgrColor, MsgrFont).
- Validated value types use a failable `init?(_ raw:)` that normalizes input and returns nil on invalid; stored property `value`; conform to Equatable, Hashable, Sendable.
- Every public type has a `///` doc comment explaining why/what invariant it holds; M0 placeholders note what lands later.
- Tests are XCTest `final class <Type>Tests: XCTestCase` with `func test<Behavior>()` names, importing the module under test directly; invariants (limits, formats) are asserted explicitly.
- SwiftUI views are `public struct ... : View` with an explicit `public init() {}` when exported from a package.
- Formatting: 4-space indent, max width 120 (lint warn 120 / error 140), wrap arguments and collections before-first, no explicit `self`, file headers stripped; trailing commas allowed.
- No force unwrapping (SwiftLint opt-in force_unwrapping) and no implicitly unwrapped optionals; fatalError requires a message.
- Imports sorted alphabetically (e.g. `import MsgrAppShell` before `import SwiftUI`).
- Generated artifacts (Xcode project, Info.plist) are produced via `make xcodeproj` from project.yml, never edited by hand.

## Key Invariants — Never Break These
- Module dependencies only point DOWN: MsgrCore (no deps) <- {MsgrDesign, MsgrAPI, MsgrSecurity} <- {MsgrRegistration, MsgrStorage} <- MsgrProtocol <- MsgrAppShell <- App, and MsgrStorage <- {MsgrChatsFeature, MsgrConversationFeature} <- MsgrAppShell; MsgrChatsFeature never imports GRDB, LibSignalClient or MsgrAPI (chat search can never reach the network); MsgrConversationFeature never imports GRDB, LibSignalClient, MsgrAPI or MsgrProtocol (it sends only through the ConversationMessaging seam the shell fills); MsgrDesign, MsgrAPI and MsgrSecurity never import each other, nor do MsgrRegistration and MsgrStorage; MsgrProtocol never imports MsgrRegistration or SwiftUI; LibSignalClient is linked only by MsgrRegistration, MsgrStorage and MsgrProtocol (AppShell never imports it); GRDB/SQLCipher is linked only by MsgrStorage; MsgrRegistration and MsgrStorage never import SwiftUI. MsgrCore never imports SwiftUI or any other package module; enforced by Package.swift target dependencies.
- No third-party UI frameworks; all message cryptography comes only from LibSignalClient (the jonathan132c/libsignal-client-swift wrapper, never signalapp/libsignal directly) — never another crypto library, never a hand-rolled primitive or reimplementation of X3DH/PQXDH/Double Ratchet/Sesame. The single carve-out is SQLCipher (via the duckduckgo/GRDB.swift fork, exact 3.0.0), and only as the database-at-rest page cipher in MsgrStorage — never for message or key crypto.
- All message content is end-to-end encrypted on device by LibSignalClient; the server only ever sees ciphertext and routing metadata.
- Device credentials (identity keys, registration, auth tokens) live only in the Keychain with a ThisDeviceOnly accessibility class — never in UserDefaults, never in iCloud backups. MsgrKeychain writes every item WhenUnlockedThisDeviceOnly, non-synchronizable, in the data-protection keychain.
- CredentialStore writes identityKeyPair, registrationId, then deviceCredential LAST (all or none); a credential without its keys is corrupt, deleted, and registration restarts. The registration-lock PIN is never stored.
- The phone number, verification code and PIN never reach os_log/print or an error description: no logging call in MsgrSecurity, MsgrRegistration or MsgrAppShell/Registration (SwiftLint no_logging_of_secrets), RegistrationFailure never wraps MsgrAPIError, and E164/VerificationCode/RegistrationLockPin redact their descriptions.
- The local database is encrypted at rest with a key held in the Keychain: SQLCipher keyed from the Keychain dbKey (32 bytes from SecRandomCopyBytes, created only when neither key nor file exists), cipher_memory_security ON, iOS file protection completeUntilFirstUserAuthentication. A missing dbKey with an existing msgr.sqlite throws MsgrStorageError.keyMissingForExistingDatabase and touches nothing — the key is never re-created; a Keychain read error is keychainUnavailable, never "no key". MsgrSignalProtocolStore stores records only as serialize() bytes, runs every method in the one GRDB write queue, and refuses a changed identity for sending until markIdentityTrusted. No logging call in MsgrStorage (SwiftLint no_logging_in_storage).
- Prekeys (MSGR-4.4-IOS): every key id comes from the one monotonic `prekey_state.next_key_id` counter, reserved and committed BEFORE the key is generated, never reused and never wrapped past Int32.max (`preKeyIdSpaceExhausted`); the initial-upload, uploaded-signed and uploaded-last-resort markers are set only after a 2xx, so a crash re-runs idempotently. On the wire an EC key is its 33-byte serialize(); a Kyber key is the raw 1568 bytes (KEMPublicKey.serialize() minus its 0x08 type byte, `KyberWireKey` refuses anything else) and its signature is over 0x08 || key. A one-time Kyber record is marked used once (a second use throws); a last-resort one is never marked used but refuses a repeated (id, signed id, base key). 409 IDENTITY_KEY_MISMATCH is the fatal Re-register state; 409 PREKEY_POOL_FULL falls back to count-and-refill. No logging call in MsgrProtocol (SwiftLint no_logging_in_protocol). In a UI-test launch the shell builds no PreKeyManager (no network).
- Screenshots and screen recording are blocked on sensitive screens (conversations, linking, recovery). Anything weakening a security-posture rule is a security review, not a code review.
- Every package also builds for macOS (platforms iOS 17 / macOS 14) so `swift build` / `swift test` run on any Apple-silicon Mac and on the hosted CI runner without a simulator (the LibSignalClient xcframework has a macOS arm64 slice only).
- Msgr.xcodeproj and App/Info.plist are generated from project.yml by xcodegen and must never be committed or hand-edited; change project.yml instead.
- Design tokens: hex values in Sources/MsgrDesign/Tokens.swift are the design source of truth; nothing outside that file spells a color.
- BuildInfo.version is the single statement of the marketing version and must be a dotted numeric triple (pinned by BuildInfoTests).
- DeviceName is trimmed of surrounding whitespace, rejected (nil) when blank, and capped at DeviceName.maxLength = 50 characters (pinned by DeviceNameTests).
- App/MsgrApp.swift stays a thin @main entry that only shows ShellView (plus the one `@UIApplicationDelegateAdaptor(MsgrAppDelegate.self)` line; every delegate behaviour lives in MsgrAppShell); ShellView is the launch router (registration while CredentialStore.launchState() is .needsRegistration, MainTabView otherwise).
- The UI-test keychain seam (`-msgr-ui-test-keychain empty|registered`, UITestLaunchMode) is compiled only under `#if DEBUG`; Release always uses MsgrKeychain. In a UI-test launch the database is a throwaway SQLCipher file in a fresh temporary directory keyed through the in-memory keychain, optionally seeded by `-msgr-ui-test-chats artboard|artboard-no-request|conversation|empty` (ChatListFixture, DEBUG-only) — never the real msgr.sqlite.
- One database per process: AppEnvironment's LaunchDatabase opens MsgrDatabase once and shares it between the prekey lifecycle, the chat list and the conversation screens; never open a second MsgrDatabase/DatabaseQueue on the same file.
- Chat list (MSGR-4.5-IOS): every visual value goes through ChatListStyle, which maps only to MsgrDesign tokens; message requests are counted, never listed; a row's name comes only from the conversation title ("Unknown" otherwise), never a number or aci; every chip, button and row is at least 44 pt tall; the `messages_bump_conversation` trigger keeps `conversations.last_message_at` current for every writer.
- Messaging (MSGR-4.6-IOS): every content document is the canonical v1 JSON of docs/content-schema.md (sorted keys, no whitespace, `/` unescaped), zero-padded to the next multiple of 160 bytes, and leaves only as LibSignalClient ciphertext per device; envelope type `prekey` / `ciphertext` mirrors CiphertextMessage.messageType. A changed, unverified identity is refused for sending (MessageSendFailure.untrustedIdentity), never auto-trusted. A 409 / 410 earns exactly one retry. EnvelopeProcessor checks processed_envelopes BEFORE decrypting and applies the message / receipt / typing write and the guid row in ONE MessageStore transaction; an unknown kind is an Unsupported system row, never dropped; a decrypt failure is an Undecryptable system row (MSGR-4.7-IOS) offering Reset secure session. Status only moves forward (NULL pending < sent < delivered < read). Read receipts and typing indicators obey PrivacyPreferences (on until MSGR-4.8-IOS); delivery receipts are never gated. The conversation screen never receives an aci; its composer sets textContentType(.none); no logging call in MsgrConversationFeature (SwiftLint no_logging_in_conversation). The conversation screen is registered as sensitive (`.msgrSensitiveScreen(.conversation)`); the capture block itself is MSGR-4.8-IOS.
- Conversation screen: every visual value goes through ConversationStyle, which maps only to MsgrDesign tokens; every control is at least 44 pt; Voice / Video call stay disabled until MSGR-8.3-IOS, attachment and voice recording inert until MSGR-5.5-IOS. In a UI-test launch the conversation's messaging is NoopConversationMessaging (no network), seeded by `-msgr-ui-test-chats conversation` (ConversationFixture, DEBUG-only).
- Live delivery (MSGR-4.7-IOS): an envelope is acked (socket `{"ack": guid}` / `DELETE /messages/{guid}`) ONLY after its EnvelopeProcessor transaction committed; DeliveryCoordinator serialises the socket and the pull path through one FIFO gate (one envelope at a time) and drains GET /messages on every connect. A decrypt failure is recorded as an Undecryptable system row and acked (poison-proof); an unknown envelope type / invalid source is markProcessed and acked; a transient `.storage` / `.missingCredential` failure is NEVER acked. Close code 4409 is terminal (no reconnect, "Signed in elsewhere" banner); other closes reconnect at 1 s, 2 s, 4 s … 60 s ±20 %, reset by a handled frame. Local notifications carry the conversation title (or "Unknown") and "New message" only — never the body, an aci or a number; the push token is never logged. A UI-test launch builds no DeliveryModel (no socket, no push, no network). Drains hand prekey rotation to the shell's PreKeySetupModel (one PreKeyManager at a time). No logging call in MsgrAPI (SwiftLint no_logging_in_api). The Push Notifications entitlement (aps-environment) is generated from project.yml; the App ID needs the capability for signing.
- Swift 6 language mode with complete strict concurrency; public value types are Sendable.
- `make gate` is THE gate (swift build, swift test, swiftlint --strict, scripts/lint-selftest.sh proving that leg can fail, swiftformat --lint, plist-check); absent tools are skipped, never failed, but a present tool's failure fails the gate.
- CI is `.github/workflows/claude-quality-gate.yml` on macos-latest: `swift build && swift test`, then swiftlint --strict + its lint-selftest, swiftformat --lint and the Info.plist check as REQUIRED legs (CI installs the tools).
- MsgrAPI never logs a request/response body, a websocket frame, an Authorization header, a push token or an aci-bearing URL; MSGR_BASE_URL must be https:// and ATS stays strict (no NSAllowsArbitraryLoads, no exception domains).
- UI and app-hosted test targets live only in project.yml, never Package.swift, so `swift test` stays simulator-free.
- Licensing: linking LibSignalClient puts the combined work under AGPL-3.0; 'Signal' name/branding must not be used (msgr has its own branding).

<!-- BEGIN gantry (generated inventory — kept in sync by /scaffold-bootstrap & /scaffold-update; do not hand-edit between these markers) -->

## Quality Gate
```bash
make gate   # swift build, swift test, then swiftlint --strict (+ its lint-selftest) and swiftformat --lint (skipped when absent)
```
Run `/quality-gate` to run the full gate automatically.

## Custom Skills
- `/quality-gate` — Use when checking that a change is ready to commit or ship: runs msgr-ios's gate (swift build, swift test, swiftlint --strict + lint-selftest, swiftformat --lint) via make gate.
- `/run-xcodeproj` — Use when regenerating the Xcode project (Msgr.xcodeproj) and App/Info.plist from project.yml with xcodegen.
- `/run-format` — Use when applying SwiftFormat to the whole tree (rewrites files in place).

## Custom Agents
- the `core-model-specialist` agent — Use when adding or changing a value type, invariant, or test in MsgrCore (DeviceName, BuildInfo, and later session/identity/contact types).
- the `design-tokens-specialist` agent — Use when changing a color, font, or other design token in MsgrDesign, or when someone needs a new token for a screen.
- the `app-shell-specialist` agent — Use when building or changing a SwiftUI screen, navigation, or the composition root in MsgrAppShell, or touching the @main entry in App/.
- the `build-gate-specialist` agent — Use when adding a SwiftPM target or dependency, changing Package.swift, project.yml, the Makefile gate, SwiftLint/SwiftFormat rules, .gitignore, or CI under .github/.
- the `security-posture-reviewer` agent — Use when a change touches keys, credentials, Keychain, encryption at rest, LibSignalClient integration, screen-capture blocking, or anything that might weaken msgr's security posture.

## Custom Workflows
- `/domain-review` — review the current diff across this project's domains, adversarially verify each finding, then run the quality gate.

## Flake Hunt
```bash
bash test/flake_hunt.sh '<gate command>' [N] [K]
```
Report-only: runs the gate N times (default 8) with K busy-loop CPU hogs alive (default: the core count), names every test row that was red in one run and green in another, and exits 0 either way.

Never assert on an asynchronous effect after a fixed sleep or right after the call that triggers it; wait on the effect's own signal (a promise the fake resolves, a pid exiting, a file appearing), bounded and named.

<!-- END gantry -->
