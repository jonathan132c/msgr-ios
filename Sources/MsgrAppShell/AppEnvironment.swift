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
/// The encrypted database is opened ONCE per process (`LaunchDatabase`) and shared, keeping the one-`DatabaseQueue`
/// invariant. In a DEBUG UI-test launch it is a throwaway SQLCipher file in a fresh temporary directory, keyed through
/// the in-memory keychain and optionally seeded (`-msgr-ui-test-chats`), so a UI test never touches the real
/// `msgr.sqlite` or the real Keychain.
struct AppEnvironment: Sendable {
    let baseURL: URL
    let keychain: any KeychainStoring
    let database: LaunchDatabase
    let preferences: PrivacyPreferencesCache

    /// Built on first access (the first `ShellView`), exactly once.
    static let launch: AppEnvironment = {
        let keychain = makeKeychain()
        let database = makeDatabase(keychain: keychain)
        return AppEnvironment(
            baseURL: MsgrBaseURL.requireFromMainBundle(),
            keychain: keychain,
            database: database,
            preferences: PrivacyPreferencesCache(database: database)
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
                    usernameResolver: resolver
                )
            }
        #endif
        let groups = LiveGroupCreator(
            messaging: LiveConversationMessaging(
                database: launchDatabase,
                keychain: keychain,
                baseURL: baseURL,
                credential: credential,
                preferences: { [preferences] in preferences.current() }
            )
        )
        return ChatListModel(makeStore: makeStore, usernameResolver: resolver, groupCreator: groups)
    }

    /// The conversation screen's model for `conversationID` over the shared database. Messaging is the live pipeline
    /// (`LiveConversationMessaging`: MessageSender + ReadReceiptCoordinator for `credential`), built on first use, and
    /// safety numbers come from `LiveSafetyNumbers` (MSGR-2.7-IOS) for the same credential. A DEBUG UI-test launch
    /// gets no-op messaging (it never reaches a server), the fixture's pinned safety number (`FixtureSafetyNumbers`:
    /// no identity is computed) and, with the conversation fixture, the
    /// fixture's clock, calendar and a 24-hour locale (en_GB), so times read 13:58 / 14:02 / 14:06 and Mara's typing
    /// row stays up. Receiving is
    /// `makeDelivery` (MSGR-4.7-IOS), which writes into the same database the screen observes.
    @MainActor
    func makeConversation(conversationID: String, credential: DeviceCredential) -> ConversationModel {
        let launchDatabase = database
        let makeStore: @Sendable () throws(MsgrStorageError) -> MessageStore = {
            try MessageStore(database: launchDatabase.database())
        }
        #if DEBUG
            if UITestLaunchMode.isActive() {
                guard UITestLaunchMode.chatsFixture() == .conversation else {
                    // MSGR-6.3-IOS: the group fixture's info screen comes from the in-memory artboard group.
                    return ConversationModel(
                        conversationID: conversationID,
                        makeStore: makeStore,
                        messaging: NoopConversationMessaging(),
                        safetyNumbers: FixtureSafetyNumbers(),
                        groups: UITestLaunchMode.chatsFixture() == .group ? FixtureGroupManaging() : NoopGroupManaging()
                    )
                }
                let calendar = UITestLaunchMode.fixtureCalendar
                let now = ConversationFixture.artboardNow(calendar: calendar)
                return ConversationModel(
                    conversationID: conversationID,
                    makeStore: makeStore,
                    messaging: NoopConversationMessaging(),
                    safetyNumbers: FixtureSafetyNumbers(),
                    now: { now },
                    calendar: calendar,
                    locale: Locale(identifier: "en_GB")
                )
            }
        #endif
        // One actor is both the messaging and the group seam (MSGR-6.3-IOS), so they share one MessageSender.
        let live = LiveConversationMessaging(
            database: launchDatabase,
            keychain: keychain,
            baseURL: baseURL,
            credential: credential,
            preferences: { [preferences] in preferences.current() }
        )
        return ConversationModel(
            conversationID: conversationID,
            makeStore: makeStore,
            messaging: live,
            safetyNumbers: LiveSafetyNumbers(database: launchDatabase, keychain: keychain, credential: credential),
            groups: live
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
                return AppLockController(
                    enabled: UITestLaunchMode.forcesAppLock(),
                    authenticator: UITestLaunchMode.Authenticator()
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
    /// the stored username (MSGR-4.9-IOS); one that cannot be read shows Not set.
    @MainActor
    func makePrivacySettings(credential: DeviceCredential, appLock: AppLockController) -> PrivacySettingsModel {
        #if DEBUG
            if UITestLaunchMode.isActive() {
                return PrivacySettingsModel(
                    store: preferences,
                    registrationLock: UITestLaunchMode.RegistrationLock(),
                    appLock: appLock,
                    account: PrivacySettingsFixture.account
                )
            }
        #endif
        let username = try? UsernamePreferenceStore(database: database).loadUsername()
        return PrivacySettingsModel(
            store: preferences,
            registrationLock: ClientRegistrationLock(client: MsgrClient(baseURL: baseURL, credential: credential)),
            appLock: appLock,
            account: AccountSummary(username: username?.value, linkedDevices: nil, backupsOn: false)
        )
    }

    private static func makeAuthenticator() -> any DeviceOwnerAuthenticating {
        #if canImport(LocalAuthentication)
            LAContextAuthenticator()
        #else
            NoDeviceOwnerAuthentication()
        #endif
    }

    /// Live delivery for the registered `credential` (MSGR-4.7-IOS), or nil in a DEBUG UI-test launch (no network,
    /// no socket, no push). There is ONE per process (`DeliveryHub.current`): a second call returns it, now handing
    /// drains' prekey rotation to `preKeySetup`. The database, the protocol stack (store, MessageStore, MessageSender,
    /// EnvelopeProcessor) and the socket are built on the model's first trigger.
    @MainActor
    func makeDelivery(credential: DeviceCredential, preKeySetup: PreKeySetupModel?) -> DeliveryModel? {
        #if DEBUG
            if UITestLaunchMode.isActive() {
                return nil
            }
        #endif
        if let existing = DeliveryHub.current {
            existing.preKeySetup = preKeySetup ?? existing.preKeySetup
            return existing
        }
        let keychain = keychain
        let launchDatabase = database
        let preferences = preferences
        let client = MsgrClient(baseURL: baseURL, credential: credential)
        let delivery = DeliveryModel(
            client: client,
            makeParts: { hooks in
                let database = try launchDatabase.database()
                let store = MsgrSignalProtocolStore(database: database, keychain: keychain)
                let messages = MessageStore(database: database)
                let processor = EnvelopeProcessor(
                    store: store,
                    messages: messages,
                    sender: MessageSender(
                        store: store,
                        messages: messages,
                        client: client,
                        preferences: { preferences.current() }
                    ),
                    localAci: credential.aci,
                    localDeviceId: credential.deviceId
                )
                let request = try client.webSocketRequest()
                let coordinator = DeliveryCoordinator(
                    processor: processor,
                    messages: messages,
                    client: client,
                    makeSocket: { onEvent in MessageSocket(request: request, onEvent: onEvent) },
                    afterDrain: hooks.afterDrain,
                    onNewText: hooks.onNewText,
                    onReplaced: hooks.onReplaced
                )
                return DeliveryModel.Parts(coordinator: coordinator, messages: messages)
            },
            notifier: Self.makeNotifier(),
            registerForPush: Self.registerForPush
        )
        delivery.preKeySetup = preKeySetup
        DeliveryHub.current = delivery
        return delivery
    }

    private static func makeNotifier() -> (any NewMessageNotifying)? {
        #if os(iOS)
            LocalMessageNotifier()
        #else
            nil
        #endif
    }

    @MainActor
    private static func registerForPush() {
        #if canImport(UIKit)
            UIApplication.shared.registerForRemoteNotifications()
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
    private static func makeDatabase(keychain: any KeychainStoring) -> LaunchDatabase {
        #if DEBUG
            if UITestLaunchMode.isActive() {
                return LaunchDatabase { () throws(MsgrStorageError) in
                    let database = try UITestLaunchMode.openSeededDatabase(keychain: keychain)
                    ExpiryJob.purge(database, now: Date())
                    return database
                }
            }
        #endif
        // MSGR-5.3-IOS: what expired while the app was closed is deleted inside the one open, before any consumer
        // (the chat list first) can read it.
        return LaunchDatabase { () throws(MsgrStorageError) in
            let database = try MsgrDatabase.open(at: MsgrDatabase.defaultURL(), keychain: keychain)
            ExpiryJob.purge(database, now: Date())
            return database
        }
    }

    private static func makeKeychain() -> any KeychainStoring {
        #if DEBUG
            if let keychain = UITestLaunchMode.keychain() {
                return keychain
            }
        #endif
        return MsgrKeychain()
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
