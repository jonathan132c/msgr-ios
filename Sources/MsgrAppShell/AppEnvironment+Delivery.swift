import Foundation
import MsgrAPI
import MsgrProtocol
import MsgrRegistration
import MsgrSecurity
import MsgrSettingsFeature
import MsgrStorage
#if canImport(UIKit)
    import UIKit
#endif

/// The after-commit hand-offs the delivery stack's `EnvelopeProcessor` is built with.
struct ProcessorHandoffs {
    /// The phone's linked-state producer (MSGR-7.4-IOS).
    let snapshot: LinkedStateSnapshotCoordinator
    /// The group-disband confirmation (MSGR-33.15-IOS).
    let disband: GroupWiper
    /// A linked device's initial-state importer (MSGR-32.13-IOS); nil on the phone.
    let importer: (any SnapshotChunkHandling)?
}

extension AppEnvironment {
    /// Live delivery for the registered `credential` (MSGR-4.7-IOS), or nil in a DEBUG UI-test launch (no network,
    /// no socket, no push). There is ONE per process (`DeliveryHub.current`): a second call returns it, now handing
    /// drains' prekey rotation to `preKeySetup`. The database, the protocol stack (store, MessageStore, MessageSender,
    /// EnvelopeProcessor) and the socket are built on the model's first trigger.
    @MainActor
    func makeDelivery(credential: DeviceCredential, preKeySetup: PreKeySetupModel?) -> DeliveryModel? {
        #if DEBUG
            if UITestLaunchMode.isActive() {
                if UITestInAppBanner.isRequested {
                    return UITestInAppBanner.shared.makeDelivery(environment: self, credential: credential)
                }
                return nil
            }
        #endif
        if let existing = DeliveryHub.current {
            existing.preKeySetup = preKeySetup ?? existing.preKeySetup
            return existing
        }
        let environment = self
        let preferences = preferences
        // MSGR-32.8-IOS: the drain's client tells the linked-device unlink path about a 401.
        let client = makeDeviceClient(credential: credential)
        let delivery = DeliveryModel(
            client: client,
            makeParts: { hooks in
                try environment.makeDeliveryParts(hooks: hooks, client: client, credential: credential)
            },
            notifier: Self.makeNotifier(),
            authorizer: Self.makeNotificationAuthorizer(),
            registerForPush: Self.registerForPush,
            // MSGR-4.10-IOS: the preview gate's stored inputs, nil (= hidden) while the store is unreadable. The live
            // app lock is attached by the shell (`appLock`) once it builds one.
            messagePreviews: { preferences.storedMessagePreviews() },
            storedAppLock: { preferences.stored()?.appLock },
            // MSGR-20.8-IOS: the in-app incoming cue (iOS only), gated on UIApplication's own active state and
            // (MSGR-20.5-IOS) on the stored In-app sounds switch.
            sounds: Self.makeMessageSounds(setting: preferences)
        )
        delivery.preKeySetup = preKeySetup
        delivery.localAci = credential.aci
        DeliveryHub.current = delivery
        return delivery
    }

    static func makeNotifier() -> (any NewMessageNotifying)? {
        #if os(iOS)
            LocalMessageNotifier()
        #else
            nil
        #endif
    }

    /// MSGR-20.8-IOS: the live in-app cues (`MessageSounds`, iOS only); macOS builds get none. MSGR-20.2-IOS: always
    /// the ONE shared player, so the incoming cue (`DeliveryModel`) and the outgoing cue (`LiveConversationMessaging`)
    /// never build a second player or session. MSGR-20.5-IOS: behind `InAppSoundGate`, which reads the stored
    /// In-app sounds choice (`setting`) at every cue, so off silences both cues without touching the player.
    @MainActor
    static func makeMessageSounds(setting: any InAppSoundsStoring) -> (any MessageSounding)? {
        #if os(iOS)
            InAppSoundGate(inner: MessageSounds.shared, setting: setting)
        #else
            nil
        #endif
    }

    @MainActor
    static func registerForPush() {
        #if canImport(UIKit)
            UIApplication.shared.registerForRemoteNotifications()
        #endif
    }

    /// The protocol stack one `DeliveryModel` drives, over the shared database: store, MessageStore, MessageSender
    /// (with the profile key every text carries, MSGR-2.9-IOS), EnvelopeProcessor, and the coordinator with its socket
    /// and the profile refresher. A background launch (a push before any scene) gets its profile key here at the
    /// latest.
    func makeDeliveryParts(
        hooks: DeliveryModel.Hooks,
        client: MsgrClient,
        credential: DeviceCredential
    ) throws -> DeliveryModel.Parts {
        let database = try database.database()
        let hub = profiles
        let preferences = preferences
        let store = MsgrSignalProtocolStore(database: database, keychain: keychain)
        let messages = MessageStore(database: database, attachmentFiles: attachmentFiles)
        let profileParts = try? hub.parts(for: credential)
        let sender = MessageSender(
            store: store,
            messages: messages,
            client: client,
            preferences: { preferences.current() },
            localProfileKey: { hub.localProfileKey(for: credential) },
            transport: attachmentTransport,
            attachmentStore: attachmentStore
        )
        let (wiper, disbandSync) = Self.makeDisbandSync(client: client, messages: messages, database: database)
        let snapshots = LinkedStateSnapshotCoordinator(
            sender: sender, inventory: LinkedStateInventoryStore(database: database), client: client
        )
        let processor = makeProcessor(
            store: store, messages: messages, sender: sender, credential: credential,
            handlers: ProcessorHandoffs(
                snapshot: snapshots, disband: wiper,
                importer: makeSnapshotChunkHandler(credential: credential, database: database)
            )
        )
        let request = try client.webSocketRequest()
        let coordinator = DeliveryCoordinator(
            processor: processor,
            messages: messages,
            client: client,
            makeSocket: { onEvent in MessageSocket(request: request, onEvent: onEvent) },
            beforeDrain: disbandSync,
            afterDrain: Self.afterDrain(hooks.afterDrain, retryingDisbandsWith: wiper),
            onNewText: hooks.onNewText,
            onReplaced: hooks.onReplaced,
            profiles: profileParts?.refresher,
            // MSGR-4.21-IOS: the Notification Service Extension drains the same mailbox; one envelope at a time across
            // both processes (`envelopeLock`), so neither decrypts what the other is processing.
            onAttachmentAcked: hooks.onAttachmentAcked, envelopeLock: deliveryLock,
            // MSGR-19.5-IOS: a peer's reaction to this account's message notifies like a new text.
            onReaction: hooks.onReaction,
            onUnlinked: hooks.onUnlinked
        )
        let accountState = Self.startAccountStatePublisher(sender: sender, database: database, credential: credential)
        return DeliveryModel.Parts(
            coordinator: coordinator, messages: messages, profiles: profileParts,
            downloader: AttachmentDownloader(
                messages: messages, client: client, transport: attachmentTransport,
                store: attachmentStore, claims: attachmentDownloads
            ),
            accountState: accountState.publisher, accountStateStart: accountState.start, localAci: credential.aci
        )
    }

    /// The delivery stack's `EnvelopeProcessor` with every after-commit hand-off installed (kept out of
    /// `makeDeliveryParts` for its body length, MSGR-33.15-IOS).
    private func makeProcessor(
        store: MsgrSignalProtocolStore,
        messages: MessageStore,
        sender: MessageSender,
        credential: DeviceCredential,
        handlers: ProcessorHandoffs
    ) -> EnvelopeProcessor {
        EnvelopeProcessor(
            store: store,
            messages: messages,
            sender: sender,
            localAci: credential.aci,
            localDeviceId: credential.deviceId,
            // MSGR-8.3-IOS: decrypted call steps go to the process's ONE call coordinator (the same one the call
            // screen drives), after their envelope committed and before it is acked.
            callHandler: callStack(credential: credential).coordinator,
            // MSGR-7.4-IOS: an own linked device's initial-state request is answered from the production stores
            // (the coordinator itself refuses on any device but the primary and for any requester not on the roster).
            snapshotHandler: handlers.snapshot,
            // MSGR-22.4-IOS: typing documents move the process's ONE typing state, which the Chats tab and the
            // conversation screen both read.
            typing: typing,
            // MSGR-33.15-IOS: a recorded groupDisband goes to the ONE wiper for its GET /groups/{id} confirmation.
            disbandHandler: handlers.disband,
            // MSGR-32.13-IOS: on a linked device (never the phone) the primary's chunks feed the importer.
            snapshotChunkHandler: handlers.importer,
            onStoryDiscard: StoryDiscardReporter.report
        )
    }

    /// MSGR-33.15-IOS: the drain hook the coordinator runs after every connect's drain — the shell's own hook, then
    /// the pending disband confirmations started without holding the delivery gate.
    static func afterDrain(
        _ hook: @escaping @Sendable () async -> Void,
        retryingDisbandsWith wiper: GroupWiper
    ) -> @Sendable () async -> Void {
        {
            await hook()
            await wiper.scheduleRetry()
        }
    }

    /// MSGR-7.5-IOS: the store-only account-state changes (Delete for me, folders, privacy toggles) reach this
    /// account's other devices through the delivery stack's sender; the publisher observes the shared encrypted store
    /// once `AccountStateChannel` starts it. MSGR-32.4-IOS: the phone starts at once, a linked device (device id >= 2)
    /// only once its initial sync has completed. The subscription to `progress` is made BEFORE the marker is read.
    /// The task is cancelled with the delivery stack (`DeliveryModel.signOut`).
    static func startAccountStatePublisher(
        sender: any AccountStateSyncing,
        database: MsgrDatabase,
        credential: DeviceCredential,
        progress: InitialStateProgressFeed = initialStateProgressFeed
    ) -> (publisher: AccountStatePublisher, start: Task<Void, Never>) {
        let publisher = AccountStatePublisher(sender: sender, store: AccountStateStore(database: database))
        let completions = progress.updates()
        let start = AccountStateChannel.start(
            publisher,
            linked: credential.deviceId >= DeviceLinkExchange.minimumLinkedDeviceId,
            isInitialStateComplete: {
                let read = Task.detached(priority: .userInitiated) {
                    (try? LinkedStateImportStore(database: database).isInitialSyncComplete()) ?? false
                }
                return await read.value
            },
            completions: completions
        )
        return (publisher, start)
    }
}
