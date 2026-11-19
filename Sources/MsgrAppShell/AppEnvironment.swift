import Foundation
import MsgrAPI
import MsgrChatsFeature
import MsgrConversationFeature
import MsgrCore
import MsgrProtocol
import MsgrRegistration
import MsgrSecurity
import MsgrSettingsFeature
import MsgrStorage
#if canImport(UIKit)
    import UIKit
#endif

/// The composition root: process-wide dependencies built once at launch.
///
/// `launch` reads `MSGR_BASE_URL` from the app's Info.plist and refuses a non-https value with a fatal error naming
/// the key, before any screen or request exists. The keychain is the real `MsgrKeychain`; only a DEBUG build honours
/// the UI-test launch argument that swaps in an in-memory one (`UITestLaunchMode`). A registered device gets its
/// prekey lifecycle (`makePreKeySetup`): the encrypted database, the protocol store and an authenticated `MsgrClient`
/// behind a `PreKeyManager`, its chat list (`makeChatList`), its conversation screens (`makeConversation`) and its
/// live delivery (`makeDelivery`, MSGR-4.7-IOS) over the same database.
///
/// The username (MSGR-4.9-IOS) is the same row's `username` column: the Privacy screen's Username row reads it at
/// launch, the Username screen (`makeUsername`) reserves, confirms and deletes it over an authenticated `MsgrClient`,
/// and the Chats tab's New message looks usernames up through `LiveUsernameResolver`.
///
/// The Privacy preferences (MSGR-4.8-IOS) are the database's `preferences` row behind ONE in-memory cache
/// (`preferences`): the conversation's and delivery's `MessageSender`s read it on every receipt and typing send, the
/// Privacy screen (`makePrivacySettings`) saves through it, and the app lock (`makeAppLock`) starts from it.
///
/// Private profiles (MSGR-2.9-IOS) go through ONE `ProfileHub` (`profiles`, ProfileWiring.swift) over the same
/// database: delivery's `MessageSender`, the conversation screens' sender and the Settings screens share its key,
/// refresher and uploader; Find contacts (`makeContactDiscovery`, DiscoveryWiring.swift) is New message's.
/// Attachments (MSGR-5.5-IOS): ONE `EncryptedAttachmentStore` (the App Group container's `attachments`) and ONE object
/// transport (the background session on iOS) per process, shared by the conversation screens' sending and local file
/// access and by delivery's downloads. A DEBUG UI-test launch's store lives in a fresh temporary directory.
///
/// The encrypted database is opened ONCE per process (`LaunchDatabase`) and shared, keeping the one-`DatabaseQueue`
/// invariant. MSGR-4.21-IOS: it lives in the App Group container, shared with the Notification Service Extension (a
/// second process, AppEnvironment+SharedContainer.swift). In a DEBUG UI-test launch it is a throwaway SQLCipher file
/// in a fresh temporary directory, keyed through the in-memory keychain and optionally seeded (`-msgr-ui-test-chats`),
/// so a UI test never touches the real `msgr.sqlite` or the real Keychain.
struct AppEnvironment: Sendable {
    let baseURL: URL
    let keychain: any KeychainStoring
    let database: LaunchDatabase
    let preferences: PrivacyPreferencesCache
    let profiles: ProfileHub
    let attachmentStore: EncryptedAttachmentStore
    let attachmentTransport: any AttachmentObjectTransport
    /// The sender's Generate preview fetch (MSGR-5.13-IOS): ONE `LinkPreviewFetcher` (its own ephemeral session, never
    /// the relay client) shared by every conversation screen's `LiveConversationMessaging`. A `var` only so wiring
    /// tests can inject a counting fake through this production path; a UI-test launch never reaches it.
    var linkMetadata: any LinkMetadataFetching = LinkPreviewFetcher()
    /// The one in-flight set every `AttachmentDownloader` shares (delivery's and each conversation screen's), so
    /// overlapping download passes fetch each file once.
    let attachmentDownloads = AttachmentDownloadClaims()
    /// MSGR-22.4-IOS: the ONE typing state, fed by `makeDeliveryParts`, read by the Chats and conversation seams.
    let typing = TypingState()
    /// The cross-process lock live delivery processes every envelope under (MSGR-4.21-IOS); nil without the container.
    var deliveryLock: CrossProcessLock? = AppEnvironment.makeDeliveryLock()

    /// Removes expired disappearing messages' files from `attachmentStore` (every store that runs `deleteExpired`).
    var attachmentFiles: any AttachmentFileRemoving {
        EncryptedAttachmentFileRemover(store: attachmentStore)
    }

    /// Built on first access (the first `ShellView`), exactly once.
    static let launch: AppEnvironment = {
        let keychain = makeKeychain()
        let baseURL = MsgrBaseURL.requireFromMainBundle()
        let attachmentStore = makeAttachmentStore()
        let database = makeDatabase(keychain: keychain, attachmentStore: attachmentStore)
        return AppEnvironment(
            baseURL: baseURL,
            keychain: keychain,
            database: database,
            preferences: PrivacyPreferencesCache(database: database),
            profiles: ProfileHub(database: database, baseURL: baseURL),
            attachmentStore: attachmentStore,
            attachmentTransport: makeAttachmentTransport()
        )
    }()

    /// An unauthenticated client for the registration routes; device-auth routes need a credential.
    var registrationClient: MsgrClient {
        MsgrClient(baseURL: baseURL)
    }

    /// Reads and writes the registration's Keychain items as one unit.
    var credentialStore: CredentialStore {
        CredentialStore(keychain: keychain)
    }

    /// A locked background launch waits for protected storage; read failures remain retryable after unlock.
    @MainActor
    func launchState() -> LaunchState {
        let inspection: LaunchInspection
        #if canImport(UIKit)
            inspection = credentialStore
                .inspectLaunch(protectedDataAvailable: UIApplication.shared.isProtectedDataAvailable)
        #else
            inspection = credentialStore.inspectLaunch()
        #endif
        StartupTrace.record(inspection.reason)
        return inspection.state
    }

    /// A fresh registration for this device.
    @MainActor
    func makeRegistrationMachine() -> RegistrationMachine {
        RegistrationMachine(
            client: registrationClient,
            credentialStore: credentialStore,
            deviceName: Self.deviceName
        )
    }

    /// The prekey lifecycle for the registered `credential`, or nil in a UI-test launch (no database, no network).
    /// The database and authenticated client are built lazily off the main actor on the first run. A failure to open
    /// the store preserves the prior setup state and is retried on the next foreground.
    @MainActor
    func makePreKeySetup(credential: DeviceCredential) -> PreKeySetupModel? {
        #if DEBUG
            if UITestLaunchMode.isActive() {
                return nil
            }
        #endif
        let baseURL = baseURL
        let keychain = keychain
        let launchDatabase = database
        return PreKeySetupModel {
            let database = try launchDatabase.database()
            return PreKeyManager(
                store: MsgrSignalProtocolStore(database: database, keychain: keychain),
                client: MsgrClient(baseURL: baseURL, credential: credential)
            )
        }
    }

    /// The Chats tab's model over the shared database. Its store factory opens the database on the tab's first
    /// appearance and makes sure the pinned Note to Self conversation exists (so it is there from the first launch);
    /// a failure leaves the list in `.failed`, retried when the tab reappears. A DEBUG chat-fixture launch pins the
    /// clock to the fixture's date so the row times read as the artboard. New message looks usernames up for
    /// `credential` (MSGR-4.9-IOS); a UI-test launch's lookup never reaches a server and finds nobody.
    @MainActor
    func makeChatList(credential: DeviceCredential) -> ChatListModel {
        let launchDatabase = database
        let makeStore: @Sendable () throws(MsgrStorageError) -> ConversationStore = {
            let store = try ConversationStore(database: launchDatabase.database())
            try store.ensureNoteToSelf()
            return store
        }
        let resolver = LiveUsernameResolver(manager: makeUsernameManager(credential: credential))
        #if DEBUG
            if UITestLaunchMode.chatsFixture() != nil {
                let calendar = UITestLaunchMode.fixtureCalendar
                let now = ChatListFixture.artboardNow(calendar: calendar)
                return ChatListModel(
                    makeStore: makeStore,
                    now: { now },
                    calendar: calendar,
                    locale: Locale(identifier: "en_US_POSIX"),
                    folderUndoWindow: UITestLaunchMode.folderUndoWindow() ?? FolderStore.undoWindow,
                    usernameResolver: resolver,
                    contactDiscovery: UITestLaunchMode.contactDiscovery(),
                    openSystemSettings: {},
                    typing: UITestChatListTyping.seam(environment: self)
                )
            }
        #endif
        let groups = LiveGroupCreator(messaging: makeLiveMessaging(credential: credential))
        return ChatListModel(
            makeStore: makeStore,
            usernameResolver: resolver,
            contactDiscovery: makeContactDiscovery(credential: credential),
            openSystemSettings: { Self.openSystemSettings() },
            groupCreator: groups, typing: makeChatListTyping()
        )
    }

    #if DEBUG
        /// The UI-test chats fixtures that seed the conversation screen (and get the fixture's clock and locale).
        private static let conversationFixtures: [UITestLaunchMode.ChatsFixture] = [
            .conversation, .conversationPinned, .conversationAttachments, .conversationLinks, .conversationAvatar,
        ]
    #endif

    /// The conversation screen's model for `conversationID` over the shared database. Messaging is the live pipeline
    /// (`LiveConversationMessaging`: MessageSender + ReadReceiptCoordinator for `credential`), built on first use, and
    /// safety numbers come from `LiveSafetyNumbers` (MSGR-2.7-IOS) for the same credential. A DEBUG UI-test launch
    /// gets no-op messaging (it never reaches a server), the fixture's pinned safety number (`FixtureSafetyNumbers`:
    /// no identity is computed) and, with the conversation fixture, the fixture's clock, calendar and a 24-hour locale
    /// (en_GB), so times read 13:58 / 14:02 / 14:06 and Mara's stored typing row stays up. Receiving is `makeDelivery`
    /// (MSGR-4.7-IOS), which writes into the database the screen observes and the shared typing state it reads.
    @MainActor
    func makeConversation(conversationID: String, credential: DeviceCredential) -> ConversationModel {
        let launchDatabase = database
        // Delete for me (MSGR-5.7-IOS) removes the message's stored attachment files through this store.
        let files = attachmentFiles
        let makeStore: @Sendable () throws(MsgrStorageError) -> MessageStore = {
            try MessageStore(database: launchDatabase.database(), attachmentFiles: files)
        }
        // Local file access is the real encrypted store in every launch: it never reaches the network.
        let attachments = LocalConversationAttachmentAccess(database: launchDatabase, store: attachmentStore)
        #if DEBUG
            if UITestLaunchMode.isActive() {
                let fixture = UITestLaunchMode.chatsFixture()
                // MSGR-8.3/8.4-IOS: `-msgr-ui-test-call` places Voice and Video call through the fixture call
                // presentation.
                // MSGR-18.2-IOS: so does `-msgr-ui-test-contact-profile`, whose verified flag is the store's too.
                let (fixtureMessaging, fixtureSafetyNumbers) = UITestLaunchMode.conversationSeams(
                    database: launchDatabase,
                    attachmentStore: attachmentStore
                )
                guard let fixture, Self.conversationFixtures.contains(fixture) else {
                    // MSGR-6.3-IOS: the group fixture's info screen comes from the in-memory artboard group; with
                    // `-msgr-ui-test-add-members` (MSGR-6.5-IOS) Add members is scripted too, on the fixture's clock.
                    let clock = UITestLaunchMode.groupClock(fixture)
                    return ConversationModel(
                        conversationID: conversationID,
                        makeStore: makeStore,
                        messaging: fixtureMessaging,
                        attachments: attachments,
                        safetyNumbers: FixtureSafetyNumbers(),
                        groups: UITestLaunchMode.groupManaging(fixture, database: launchDatabase),
                        now: clock.now,
                        calendar: clock.calendar
                    )
                }
                let calendar = UITestLaunchMode.fixtureCalendar
                let now = ConversationFixture.artboardNow(calendar: calendar)
                return ConversationModel(
                    conversationID: conversationID,
                    makeStore: makeStore,
                    messaging: fixtureMessaging,
                    attachments: attachments,
                    safetyNumbers: fixtureSafetyNumbers,
                    now: { UITestConversationMessaging.isMixed ? UITestConversationClock.now() : now },
                    calendar: calendar,
                    locale: Locale(identifier: "en_GB")
                )
            }
        #endif
        // One actor is both the messaging and the group seam (MSGR-6.3-IOS), so they share one MessageSender.
        let live = makeLiveMessaging(credential: credential)
        return ConversationModel(
            conversationID: conversationID,
            makeStore: makeStore,
            messaging: live,
            attachments: attachments,
            recorder: Self.makeRecorder(),
            safetyNumbers: LiveSafetyNumbers(database: launchDatabase, keychain: keychain, credential: credential),
            groups: live, typing: makeConversationTyping() // MSGR-22.4-IOS: the Chats tab's typing state.
        )
    }

    /// The app lock for a registered device (MSGR-4.8-IOS), enabled from the stored App lock preference. While the
    /// store is unreadable it fails CLOSED — locked — but only on a device that can authenticate its owner, so a
    /// passcode-less phone is never stuck behind a lock it cannot open. A DEBUG UI-test launch never locks unless it
    /// asks to (`-msgr-ui-test-app-lock locked`, with a scripted authenticator that refuses once, then succeeds).
    @MainActor
    func makeAppLock() -> AppLockController {
        #if DEBUG
            if UITestLaunchMode.isActive() {
                let relocks = UITestLaunchMode.relocksOnEveryBackground()
                return AppLockController(
                    enabled: UITestLaunchMode.forcesAppLock(),
                    authenticator: UITestLaunchMode.Authenticator(alternating: relocks),
                    now: relocks ? UITestLaunchMode.relockingClock() : { ContinuousClock.now }
                )
            }
        #endif
        let authenticator = Self.makeAuthenticator()
        let enabled = preferences.stored()?.appLock ?? authenticator.canAuthenticate()
        return AppLockController(enabled: enabled, authenticator: authenticator)
    }

    /// The Privacy screen's model (MSGR-4.8-IOS) for the registered `credential`: preferences through the shared cache,
    /// the registration lock through an authenticated `MsgrClient`, App lock through the shell's `appLock`. A DEBUG
    /// UI-test launch shows the artboard's account values and never reaches a server. The live Username row starts from
    /// the stored username (MSGR-4.9-IOS); one that cannot be read shows Not set. The Secure backups row starts from
    /// the stored backup state (MSGR-9.3-IOS); one that cannot be read shows Off.
    @MainActor
    func makePrivacySettings(credential: DeviceCredential, appLock: AppLockController) -> PrivacySettingsModel {
        #if DEBUG
            if UITestLaunchMode.isActive() {
                return PrivacySettingsModel(
                    store: preferences,
                    registrationLock: UITestLaunchMode.RegistrationLock(),
                    appLock: appLock,
                    account: PrivacySettingsFixture.account,
                    deviceListing: makeDeviceListing(credential: credential)
                )
            }
        #endif
        let username = try? UsernamePreferenceStore(database: database).loadUsername()
        let client = MsgrClient(baseURL: baseURL, credential: credential)
        return PrivacySettingsModel(
            store: preferences,
            registrationLock: ClientRegistrationLock(client: client),
            appLock: appLock,
            account: AccountSummary(
                username: username?.value,
                linkedDevices: nil,
                backupState: storedBackupState()
            ),
            discoverability: LiveDiscoverability(hub: profiles, credential: credential),
            deviceListing: makeDeviceListing(credential: credential)
        )
    }

    private static func makeAuthenticator() -> any DeviceOwnerAuthenticating {
        #if canImport(LocalAuthentication)
            LAContextAuthenticator()
        #else
            NoDeviceOwnerAuthentication()
        #endif
    }

    /// The name sent (encrypted) at registration: the device model ("iPhone"); the user can rename it later.
    @MainActor
    static var deviceName: DeviceName {
        #if canImport(UIKit)
            if let model = DeviceName(UIDevice.current.model) {
                return model
            }
        #endif
        guard let fallback = DeviceName("msgr device") else {
            preconditionFailure("the fallback device name is not blank")
        }
        return fallback
    }
}

/// The launch-time builders of the shared database and Keychain (kept apart from the screen factories above).
extension AppEnvironment {
    private static func makeDatabase(
        keychain: any KeychainStoring,
        attachmentStore: EncryptedAttachmentStore
    ) -> LaunchDatabase {
        #if DEBUG
            if UITestLaunchMode.isActive() {
                let files = EncryptedAttachmentFileRemover(store: attachmentStore)
                return LaunchDatabase { () throws(MsgrStorageError) in
                    let database = try UITestLaunchMode.openSeededDatabase(
                        keychain: keychain,
                        attachmentStore: attachmentStore
                    )
                    ExpiryJob.purge(database, attachmentFiles: files, now: Date())
                    files.removeOrphans(in: database, now: Date())
                    try? MessageStore(database: database).pruneExtensionNotified()
                    return database
                }
            }
        #endif
        // MSGR-4.21-IOS: the store lives in the App Group container, and no container is a loud failure, never a
        // fallback. `openSharedStore` (AppEnvironment+SharedContainer.swift) moves an older install's files in, purges
        // any plaintext temp file that move carried (MSGR-11.86-IOS), opens the database, deletes what expired while
        // the app was closed (MSGR-5.3-IOS), sweeps orphaned attachment files (MSGR-11.25-IOS) and prunes stale
        // extension-notified markers (MSGR-11.86-IOS) — all inside the one open, before any consumer reads.
        return LaunchDatabase { () throws(MsgrStorageError) in
            try openSharedStore(
                root: SharedContainer.url(),
                legacyRoot: SharedContainerMigrator.applicationSupport(),
                keychain: keychain,
                attachmentStore: attachmentStore
            )
        }
    }

    /// The real Keychain, its extension-shared items in the app + extension's shared access group (MSGR-4.21-IOS):
    /// older SHARED items are moved to AfterFirstUnlockThisDeviceOnly at every launch until all are
    /// (`KeychainAccessibilityMigration`: in place, idempotent; an item still unreadable on a locked phone is retried
    /// at the next launch). The app-only items (the secure-backup keys) stay WhenUnlockedThisDeviceOnly in the app's
    /// own default group and are never migrated (MSGR-11.86-IOS).
    private static func makeKeychain() -> any KeychainStoring {
        #if DEBUG
            if let keychain = UITestLaunchMode.keychain() {
                return keychain
            }
        #endif
        let keychain = MsgrKeychain(accessGroup: MsgrKeychain.sharedAccessGroup)
        KeychainAccessibilityMigration.run(on: keychain)
        return keychain
    }
}

#if !canImport(LocalAuthentication)
    /// Where LocalAuthentication does not exist there is no device owner to ask: the lock can never be turned on.
    private struct NoDeviceOwnerAuthentication: DeviceOwnerAuthenticating {
        func canAuthenticate() -> Bool {
            false
        }

        func authenticate(reason _: String) async -> Bool {
            false
        }
    }
#endif
