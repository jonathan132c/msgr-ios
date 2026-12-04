// swift-tools-version: 6.0
// msgr-ios — the native iOS app for msgr, a Signal-style end-to-end-encrypted private messenger.
//
// One library per responsibility, a dependency graph that only points DOWN
// (Core ← {Design, API, Security} ← {Registration, Storage} ← {Protocol, ChatsFeature, ConversationFeature} ←
// AppShell, {Core, Design, API, Security} ← SettingsFeature ← AppShell, and {Core, API, Security, Registration,
// Storage, Protocol} ← NotificationService ← AppShell — NotificationService is also the extension's whole library;
// MSGR-28.4-IOS: {Core, Design, Security, Storage, Protocol} ← ShareExtension, the share extension's whole library,
// which nothing above it imports), and no third-party UI frameworks.
// Every package also builds for macOS so `swift build` and `swift test` run on any Mac (and on the hosted CI
// runner) without a simulator; the app shell itself is an xcodegen-generated Xcode project (see project.yml + README).
// UI tests and app-hosted tests live only in project.yml, never here, so `swift test` stays simulator-free.
//
// LibSignalClient (the jonathan132c/libsignal-client-swift wrapper: Signal's unmodified Swift sources over a
// prebuilt SignalFfi.xcframework) is THE protocol implementation for the whole app and the only crypto
// dependency for messages. MsgrRegistration, MsgrStorage and MsgrProtocol link it; MsgrAppShell never imports it.
// Linking it puts the combined work under AGPL-3.0.
//
// SQLCipher (inside the duckduckgo/GRDB.swift fork's prebuilt GRDB.xcframework) is the database-at-rest cipher ONLY:
// it encrypts msgr.sqlite pages and is never used for message cryptography. Only MsgrStorage links it.
//
// Apple CryptoKit's AES-256-GCM (a system framework, no package edge) is the attachment BLOB cipher ONLY
// (MSGR-5.5-IOS, MsgrProtocol's AttachmentCipher: the cross-client chunked AEAD of docs/content-schema.md); the blob's
// key travels inside a LibSignalClient-encrypted content document. ImageIO, AVFoundation and QuickLook are system
// frameworks too.
//
// WebRTC (stasel/WebRTC, BSD-licensed, a prebuilt binary) is pinned in project.yml, NOT here: it is linked only by the
// iOS-only MsgrCalls app-side target (MSGR-8.3-IOS) for call MEDIA transport (DTLS-SRTP), never for message or key
// cryptography, so `swift build` / `swift test` never resolve it.
import PackageDescription

let package = Package(
    name: "Msgr",
    defaultLocalization: "en",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "MsgrCore", targets: ["MsgrCore"]),
        .library(name: "MsgrDesign", targets: ["MsgrDesign"]),
        .library(name: "MsgrAPI", targets: ["MsgrAPI"]),
        .library(name: "MsgrSecurity", targets: ["MsgrSecurity"]),
        .library(name: "MsgrRegistration", targets: ["MsgrRegistration"]),
        .library(name: "MsgrStorage", targets: ["MsgrStorage"]),
        .library(name: "MsgrProtocol", targets: ["MsgrProtocol"]),
        .library(name: "MsgrChatsFeature", targets: ["MsgrChatsFeature"]),
        .library(name: "MsgrStoriesFeature", targets: ["MsgrStoriesFeature"]),
        .library(name: "MsgrConversationFeature", targets: ["MsgrConversationFeature"]),
        .library(name: "MsgrSettingsFeature", targets: ["MsgrSettingsFeature"]),
        .library(name: "MsgrCallFeature", targets: ["MsgrCallFeature"]),
        .library(name: "MsgrCameraFeature", targets: ["MsgrCameraFeature"]),
        .library(name: "MsgrNotificationService", targets: ["MsgrNotificationService"]),
        .library(name: "MsgrShareExtension", targets: ["MsgrShareExtension"]),
        .library(name: "MsgrAppShell", targets: ["MsgrAppShell"]),
    ],
    dependencies: [
        // The wrapper tag equals the libsignal tag it was built from. Never add signalapp/libsignal directly: its
        // manifest lives at swift/Package.swift and links a locally cargo-built libsignal_ffi.
        .package(url: "https://github.com/jonathan132c/libsignal-client-swift", exact: "0.105.0"),
        // GRDB 7.4.1 + SQLCipher 4.7.0 as one prebuilt GRDB.xcframework (iOS, iOS-sim, macOS); its only product is
        // `GRDB`. Upstream GRDB's SwiftPM package has no SQLCipher product, and this fork's v6.x tags are plain GRDB
        // WITHOUT SQLCipher — never use them (MsgrDatabaseTests' cipher_version assertion catches the swap).
        .package(url: "https://github.com/duckduckgo/GRDB.swift", exact: "3.0.0"),
    ],
    targets: [
        // Pure value types and invariants (BuildInfo, DeviceName, E164, VerificationCode, RegistrationLockPin,
        // Nickname/Username (MSGR-4.9-IOS), RecoveryKey / BackupState (MSGR-9.3-IOS), later the protocol/session
        // model).
        // No package dependencies (system frameworks only: Security for SecRandomCopyBytes).
        .target(name: "MsgrCore"),
        .testTarget(name: "MsgrCoreTests", dependencies: ["MsgrCore"]),

        // Design tokens (colors, type, sizes, avatar tints) as Swift constants, the Dynamic Type font helper, and
        // the one shared screen-title component (MsgrScreenTitle) every screen draws its h1 with. MSGR-11.37-IOS adds
        // the one iOS-only camera QR reader (QRCaptureView, AVFoundation — a system framework) both scanners use.
        // MSGR-2.15-IOS adds the one shared profile-picture tile (MsgrAvatarView: ImageIO decode, never UIKit, with
        // the caller's initials placeholder) the chat list and the conversation header both draw.
        // MSGR-25.4-IOS: the palette resolves per light / dark appearance (Color(lightHex:darkHex:)) and
        // MsgrAppearance is the one resolved-appearance entry point; MsgrDesignTests pins both on the macOS host.
        .target(name: "MsgrDesign", dependencies: ["MsgrCore"]),
        .testTarget(name: "MsgrDesignTests", dependencies: ["MsgrDesign"]),

        // The HTTP client for the msgr server's /v1 wire contract: MsgrClient (one authenticated,
        // non-logging URLSession wrapper), the Codable wire types, typed MsgrAPIError, and the
        // https-only MSGR_BASE_URL launch check. MSGR-4.7-IOS adds live delivery's transport: MessageSocket (an
        // actor over URLSessionWebSocketTask, acks only after the handler committed, 1 s … 60 s ±20 % reconnects,
        // 4409 terminal) and ReconnectBackoff. MSGR-4.9-IOS adds UsernameManager (reserve / confirm with one 410
        // re-reserve / delete / lookup by the CryptoKit SHA-256 of the name, never the name). MSGR-2.9-IOS adds the
        // profile, avatar object-store (no Authorization), discoverability and discovery routes, and DiscoveryManager
        // (number hashes as a CryptoKit HMAC-SHA256 lookup digest, batches of at most 1,000, paced). Foundation (+
        // CryptoKit for those lookup digests only) — no UI, so it sits beside MsgrDesign; no logging (SwiftLint
        // no_logging_in_api).
        // MSGR-5.5-IOS also adds the
        // attachment routes (upload-url / download-url, UUID ids and https presigned URLs only) and
        // AttachmentObjectTransport (ciphertext PUT / GET on presigned URLs, never the device credential; the iOS
        // background session). Foundation (+ CryptoKit for that lookup digest only) — no UI, so it sits beside
        // MsgrDesign; no logging (SwiftLint no_logging_in_api).
        .target(name: "MsgrAPI", dependencies: ["MsgrCore"]),
        .testTarget(name: "MsgrAPITests", dependencies: ["MsgrAPI", "MsgrCore"]),

        // The Keychain: MsgrKeychain (SecItem generic passwords, ThisDeviceOnly, never synchronized).
        // MSGR-4.21-IOS: only the extension's decryption items use AfterFirstUnlockThisDeviceOnly.
        // Those items use the app + extension's shared access group.
        // Secure-backup keys stay WhenUnlockedThisDeviceOnly in the app's own group (MSGR-11.86-IOS).
        // KeychainAccessibilityMigration moves older shared items in place.
        // The KeychainStoring protocol is shared with InMemoryKeychain; KeychainItem defines the account names.
        // MSGR-4.8-IOS adds the app lock (AppLockController, 30 s grace, over DeviceOwnerAuthenticating /
        // LAContextAuthenticator) and the app-switcher shield's sequencing (AppSwitcherShieldController over
        // ShieldHosting). Foundation + Security + Observation (+ LocalAuthentication where available) — no package
        // dependencies, no logging.
        .target(name: "MsgrSecurity"),
        .testTarget(name: "MsgrSecurityTests", dependencies: ["MsgrSecurity"]),

        // Registration: the number → code → account state machine over MsgrClient, LibSignalClient key generation,
        // the device-name cipher, and the atomic credential store that decides launch routing. Pure logic, no
        // SwiftUI, so it builds and tests on macOS. The only target that links LibSignalClient.
        .target(
            name: "MsgrRegistration",
            dependencies: [
                "MsgrCore",
                "MsgrAPI",
                "MsgrSecurity",
                .product(name: "LibSignalClient", package: "libsignal-client-swift"),
            ]
        ),
        .testTarget(
            name: "MsgrRegistrationTests",
            dependencies: [
                "MsgrRegistration",
                "MsgrSecurity",
                "MsgrAPI",
                "MsgrCore",
                .product(name: "LibSignalClient", package: "libsignal-client-swift"),
            ]
        ),

        // MSGR-4.21-IOS: the store lives in the App Group container (SharedContainer; SharedContainerMigrator moves an
        // older install's files out of Application Support), in WAL mode, shared with the Notification Service
        // Extension under CrossProcessLock.
        // Encrypted local storage: MsgrDatabase opens <container>/msgr.sqlite under SQLCipher keyed from the
        // Keychain dbKey (created once, never re-created while the file exists), forward-only GRDB migrations, and
        // MsgrSignalProtocolStore — LibSignalClient's six protocol stores over those tables, records kept as
        // serialize() bytes. MSGR-4.8-IOS adds PreferencesStore (the v7 one-row `preferences` table, read as MsgrCore's
        // PrivacyPreferences — the downward MsgrStorage -> MsgrCore edge). MSGR-2.7-IOS adds SafetyNumberStore (the
        // LibSignalClient fingerprint, scan comparison and the per-contact verified flag, with no LibSignalClient type
        // in its public API) and the v8 identity-change notice. MSGR-2.9-IOS adds the v9 profile tables: ProfileStore
        // (the account's one profile key), PeerProfileStore (shared keys, decrypted profiles, same-transaction
        // conversation titles) and DiscoveredContactStore (hashes and acis only). No SwiftUI, no logging (SwiftLint
        // no_logging_in_storage); builds and tests on macOS.
        .target(
            name: "MsgrStorage",
            dependencies: [
                "MsgrCore",
                "MsgrSecurity",
                .product(name: "GRDB", package: "GRDB.swift"),
                .product(name: "LibSignalClient", package: "libsignal-client-swift"),
            ]
        ),
        .testTarget(
            name: "MsgrStorageTests",
            dependencies: [
                "MsgrStorage",
                "MsgrCore",
                "MsgrSecurity",
                .product(name: "GRDB", package: "GRDB.swift"),
                .product(name: "LibSignalClient", package: "libsignal-client-swift"),
            ]
        ),

        // The protocol lifecycle over the stores and the client: PreKeyManager (MSGR-4.4-IOS) generates, stores and
        // uploads one-time EC, one-time Kyber, signed and last-resort Kyber prekeys, rotates the signed prekey every
        // 48 h, refills the server pools below 10 and prunes stale records, with ids from a persisted monotonic
        // counter. MSGR-4.6-IOS adds the message path: the canonical ContentDocument + 160-byte ContentPadding,
        // MessageSender (session setup from GET /keys, signalEncrypt per device, PUT /messages with one 409/410 retry,
        // receipts and typing gated on PrivacyPreferences), EnvelopeProcessor (decrypt, then ONE MessageStore
        // transaction with the processed_envelopes guid) and ReadReceiptCoordinator. MSGR-4.7-IOS adds
        // DeliveryCoordinator (the websocket and the GET /messages drain through one FIFO gate into EnvelopeProcessor;
        // an undecryptable envelope becomes an Undecryptable row and is acked). MSGR-2.9-IOS adds private profiles:
        // ProfileCipher (LibSignalClient HKDF + AES-256-GCM, docs/profile-cipher.md), ProfileManager and
        // ProfileRefresher, and the profile key every outgoing text carries. Never imports MsgrRegistration or
        // SwiftUI; no logging (SwiftLint no_logging_in_protocol).
        // MSGR-5.5-IOS also adds attachments:
        // AttachmentCipher (CryptoKit chunked AES-256-GCM), ImageMetadataStripper (ImageIO), EncryptedAttachmentStore,
        // MessageSender.sendAttachment and AttachmentDownloader. Never imports MsgrRegistration or SwiftUI; no logging
        // (SwiftLint no_logging_in_protocol).
        // MSGR-8.3-IOS adds call signaling WITHOUT WebRTC: the `call` content kind (CallContent), MessageSender+Call
        // (envelope type `call`), EnvelopeProcessor's call routing, TurnCredentialCache, the PeerConnecting seam and
        // the one production CallCoordinator — all macOS-buildable and tested over a fake peer connection.
        // MSGR-9.3-IOS adds secure-backup setup: BackupKeys (LibSignalClient HKDF + PrivateKey from the recovery key),
        // BackupRequestSigner (the signed X-Backup-* headers; CryptoKit SHA-256 of the body is a digest, never a key)
        // and BackupEnroller (PUT /backups/auth, then the Keychain items) — docs/secure-backups.md. No new edge.
        // MSGR-9.4-IOS adds the archive codec and BackupRunner (gzip via Apple's Compression — a system framework, raw
        // DEFLATE plus hand-written RFC 1952 framing, not cryptography — sealed with the existing AttachmentCipher
        // chunks). No new edge.
        .target(
            name: "MsgrProtocol",
            dependencies: [
                "MsgrCore",
                "MsgrStorage",
                "MsgrAPI",
                "MsgrSecurity",
                .product(name: "LibSignalClient", package: "libsignal-client-swift"),
            ]
        ),
        .testTarget(
            name: "MsgrProtocolTests",
            dependencies: [
                "MsgrProtocol",
                "MsgrStorage",
                "MsgrSecurity",
                "MsgrAPI",
                .product(name: "GRDB", package: "GRDB.swift"),
                .product(name: "LibSignalClient", package: "libsignal-client-swift"),
            ]
        ),

        // The Chats tab (MSGR-4.5-IOS): ChatListModel (@Observable, macOS-buildable) over ConversationStore's live
        // observation, the pure ChatRowPresenter, ChatListStyle (every visual value, mapped to MsgrDesign tokens), the
        // chat list views and the new-message / new-folder sheets. Deliberately NO MsgrAPI (search can never reach the
        // network), no GRDB and no LibSignalClient: storage is reached only through MsgrStorage's public API. New
        // message's username lookup (MSGR-4.9-IOS) goes through the UsernameResolving seam the shell fills, and Find
        // contacts (MSGR-2.9-IOS) through the ContactDiscovering seam.
        .target(
            name: "MsgrChatsFeature",
            dependencies: [
                "MsgrCore",
                "MsgrDesign",
                "MsgrStorage",
            ]
        ),
        .testTarget(
            name: "MsgrChatsFeatureTests",
            dependencies: [
                "MsgrChatsFeature",
                "MsgrDesign",
                "MsgrStorage",
                "MsgrSecurity",
            ]
        ),

        // Stories list (MSGR-23.3-IOS): storage observation and pure presentation, without network/protocol imports.
        .target(name: "MsgrStoriesFeature", dependencies: ["MsgrCore", "MsgrDesign", "MsgrStorage"]),
        .testTarget(name: "MsgrStoriesFeatureTests", dependencies: [
            "MsgrStoriesFeature", "MsgrCore", "MsgrDesign", "MsgrStorage", "MsgrSecurity",
        ]),

        // The conversation screen (MSGR-4.6-IOS): ConversationModel (@Observable, macOS-buildable) over MessageStore's
        // live observation, the pure ConversationPresenter, ConversationStyle (every visual value, mapped to MsgrDesign
        // tokens) and the header / bubble / composer views. Sending, receipts and typing go through the
        // ConversationMessaging seam the app shell fills with MsgrProtocol, so this target links NO MsgrAPI,
        // MsgrProtocol, GRDB or LibSignalClient — like ChatsFeature it reaches storage only through MsgrStorage's
        // public API. MSGR-2.7-IOS adds Verify safety number (CoreImage QR code; AVFoundation scanner on iOS only)
        // behind the SafetyNumberVerifying seam, which the shell fills with MsgrStorage's SafetyNumberStore.
        // MSGR-5.5-IOS's attachments (pickers, the voice recorder and player, Quick Look, the view-once viewer)
        // decrypt files only through the ConversationAttachmentAccess seam the shell fills.
        .target(
            name: "MsgrConversationFeature",
            dependencies: [
                "MsgrCore",
                "MsgrDesign",
                "MsgrStorage",
            ]
        ),
        // LibSignalClient here is for the TESTS only: they record a real identity-key change through
        // MsgrSignalProtocolStore (MSGR-2.7-IOS). The feature target itself still never links it.
        .testTarget(
            name: "MsgrConversationFeatureTests",
            dependencies: [
                "MsgrConversationFeature",
                "MsgrDesign",
                "MsgrStorage",
                "MsgrSecurity",
                "MsgrCore",
                .product(name: "LibSignalClient", package: "libsignal-client-swift"),
            ]
        ),

        // The Privacy settings screen (MSGR-4.8-IOS): PrivacySettingsModel (@Observable, macOS-buildable), the pure
        // PrivacyRowPresenter, PrivacySettingsStyle (every visual value, mapped to MsgrDesign tokens), the views and
        // the registration-lock PIN sheet. MSGR-4.9-IOS adds the Username screen (UsernameModel over MsgrAPI's
        // UsernameManaging, UsernameStyle, UsernameView, the Core Image QR code, the UsernameStoring / pasteboard
        // seams). Persistence comes through the PrivacyPreferencesStoring / UsernameStoring seams the shell
        // fills, so this target links NO MsgrStorage, GRDB or LibSignalClient; it links MsgrAPI only for
        // ClientRegistrationLock (PUT / DELETE /accounts/registration-lock) and the username routes, and
        // MsgrSecurity for the AppLockController the App lock switch drives. The PIN passes through it, so it has no
        // logging call (SwiftLint no_logging_of_secrets). MSGR-2.9-IOS adds Who can find me by number
        // (ClientDiscoverability), the Profile screen (ProfileEditing seam) and the Notifications screen
        // (NotificationAuthorizing seam). MSGR-9.3-IOS adds secure-backup setup (BackupSetupModel / View, the sensitive
        // `.recoveryKey` screen) behind the data-only BackupEnrolling seam: it holds the recovery key in memory only
        // and
        // does no cryptography (MsgrProtocol's BackupEnroller, wired by the shell, derives and stores the keys).
        .target(
            name: "MsgrSettingsFeature",
            dependencies: [
                "MsgrCore",
                "MsgrDesign",
                "MsgrAPI",
                "MsgrSecurity",
            ]
        ),
        .testTarget(
            name: "MsgrSettingsFeatureTests",
            dependencies: [
                "MsgrSettingsFeature",
                "MsgrAPI",
                "MsgrSecurity",
                "MsgrCore",
                "MsgrDesign",
            ]
        ),

        // The call screen (MSGR-8.3-IOS): CallModel (@Observable, macOS-buildable) driven by the call coordinator's
        // callId-scoped events, the pure CallPresenter, CallStyle (every visual value, mapped to MsgrDesign tokens) and
        // CallScreenView (design/msgr/Call.dc.html's audio state, the sensitive `.call` screen). It acts only through
        // the CallSessionControlling seam the shell fills with MsgrProtocol's CallCoordinator, so it links NO MsgrAPI,
        // MsgrProtocol, MsgrStorage or WebRTC: the screen never sees an aci, an SDP, a candidate or a TURN credential.
        // WebRTC itself lives only in the iOS-only MsgrCalls target of project.yml (stasel/WebRTC, pinned there), so
        // `swift test` stays WebRTC-free and simulator-free.
        .target(
            name: "MsgrCallFeature",
            dependencies: [
                "MsgrCore",
                "MsgrDesign",
            ]
        ),
        .testTarget(
            name: "MsgrCallFeatureTests",
            dependencies: [
                "MsgrCallFeature",
                "MsgrCore",
                "MsgrDesign",
            ]
        ),

        // The camera (MSGR-31.2-IOS, design/msgr/Camera.dc.html): CameraModel (@Observable, macOS-buildable), the pure
        // CameraLensPills / CameraPresenter / CameraFlashPolicy, CameraStyle (every visual value, mapped to MsgrDesign
        // tokens), CameraScreenView (the sensitive `.camera` screen) and the CameraReviewView placeholder (the
        // `.cameraReview` screen MSGR-31.6-IOS replaces). It acts only through the CameraCapturing / CameraAuthorizing
        // / CameraSettingsStoring seams; the iOS-only LiveCameraCapture (one AVCaptureSession — a system framework) is
        // the production device. Captures go only to CameraCaptureStore's protected temporary directory, never the
        // photo library. Links only MsgrCore + MsgrDesign, like MsgrCallFeature; no logging.
        .target(
            name: "MsgrCameraFeature",
            dependencies: [
                "MsgrCore",
                "MsgrDesign",
            ]
        ),
        .testTarget(
            name: "MsgrCameraFeatureTests",
            dependencies: [
                "MsgrCameraFeature",
                "MsgrCore",
                "MsgrDesign",
            ]
        ),

        // The Notification Service Extension's whole behaviour (MSGR-4.21-IOS): NotificationServiceCore, the
        // production UNNotificationServiceExtension the extension target's principal class subclasses, which drains
        // the mailbox through the app's own DeliveryCoordinator / EnvelopeProcessor over the App Group's shared
        // database (ExtensionDelivery, under the cross-process lock) and rewrites the relay's generic alert with the
        // conversation title and — only when the shared fail-closed gate allows it — the decrypted text; plus the
        // notification vocabulary (NotificationPayload, NotificationPreviewGate, MessageNotificationContent) the app
        // shell reuses so both processes build ONE content. It depends only DOWNWARD (no MsgrAppShell: no SwiftUI,
        // UIKit screens or WebRTC in the extension, which has ~24 MB) and links LibSignalClient only through
        // MsgrRegistration / MsgrStorage / MsgrProtocol. UserNotifications is a system framework that also exists on
        // macOS, so `swift test` drives the real entry point. No logging (SwiftLint
        // no_logging_in_notification_service).
        .target(
            name: "MsgrNotificationService",
            dependencies: [
                "MsgrCore",
                "MsgrAPI",
                "MsgrSecurity",
                "MsgrRegistration",
                "MsgrStorage",
                "MsgrProtocol",
            ]
        ),

        // The share extension's whole behaviour (MSGR-28.4-IOS): the conversation picker (SharePickerModel / View /
        // Style over the App Group's shared encrypted database, opened only if it exists), ShareFlow and
        // SharedItemLoader (the share sheet's text, web links and images), and ShareOutbox — the ONE hand-off path,
        // writing only into the encrypted store (an image sealed by EncryptedAttachmentStore, text / links / key
        // material in PendingShareStore's rows). ShareExtensionCore is the iOS principal class the extension target's
        // shim subclasses. It depends only DOWNWARD and deliberately links NO MsgrAPI (the extension can never
        // transmit:
        // the app sends through its existing encrypted path), no MsgrAppShell and no WebRTC (the extension's memory is
        // small). MsgrProtocol (for EncryptedAttachmentStore) links MsgrAPI below it, so ShareExtensionIsolationTests
        // pins that no source here imports MsgrAPI or reaches a URLSession / MessageSender. No logging (SwiftLint
        // no_logging_in_share_extension).
        .target(
            name: "MsgrShareExtension",
            dependencies: [
                "MsgrCore",
                "MsgrDesign",
                "MsgrSecurity",
                "MsgrStorage",
                "MsgrProtocol",
            ]
        ),
        .testTarget(
            name: "MsgrShareExtensionTests",
            dependencies: [
                "MsgrShareExtension",
                "MsgrCore",
                "MsgrDesign",
                "MsgrSecurity",
                "MsgrStorage",
                "MsgrProtocol",
            ]
        ),

        // The app shell: ShellView (launch router between registration and the four-tab navigation), the
        // registration screens, the prekey setup banner, live delivery (DeliveryModel, the APNs app delegate, the local
        // notifier, all iOS-only pieces behind #if), the app lock screen and the app-switcher shield (MSGR-4.8-IOS),
        // the privacy preferences cache the messaging layer reads, and the composition root. Never imports
        // LibSignalClient.
        .target(
            name: "MsgrAppShell",
            dependencies: [
                "MsgrCore",
                "MsgrDesign",
                "MsgrAPI",
                "MsgrSecurity",
                "MsgrRegistration",
                "MsgrStorage",
                "MsgrProtocol",
                "MsgrChatsFeature",
                "MsgrStoriesFeature",
                "MsgrConversationFeature",
                "MsgrSettingsFeature",
                "MsgrCallFeature",
                // MSGR-31.2-IOS: the chat list's Camera sheet.
                "MsgrCameraFeature",
                // MSGR-4.21-IOS: the notification vocabulary shared with the extension (one content builder, one gate).
                "MsgrNotificationService",
            ]
        ),
        // Simulator-free setup, profile, permission and attachment lifecycle tests. MSGR-4.21-IOS: the Notification
        // Service Extension's entry-point suites live here too, over the same two-identity delivery fixtures.
        .testTarget(
            name: "MsgrAppShellTests",
            dependencies: [
                "MsgrAppShell", "MsgrProtocol", "MsgrStorage", "MsgrSecurity", "MsgrAPI", "MsgrConversationFeature",
                "MsgrCore", "MsgrChatsFeature", "MsgrSettingsFeature", "MsgrCallFeature", "MsgrNotificationService",
                "MsgrStoriesFeature",
                "MsgrRegistration",
                "MsgrCameraFeature",
                .product(name: "LibSignalClient", package: "libsignal-client-swift"),
            ]
        ),
    ]
)
