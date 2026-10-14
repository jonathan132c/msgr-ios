import Foundation
import MsgrAPI
import MsgrProtocol
import MsgrStorage
#if canImport(UIKit)
    import UIKit
#endif

/// Live delivery from the composition root (MSGR-4.7-IOS; attachment downloads MSGR-5.5-IOS).
extension AppEnvironment {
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
        let client = MsgrClient(baseURL: baseURL, credential: credential)
        let delivery = DeliveryModel(
            client: client,
            makeParts: { hooks in try parts(credential: credential, client: client, hooks: hooks) },
            notifier: Self.makeNotifier(),
            registerForPush: Self.registerForPush
        )
        delivery.preKeySetup = preKeySetup
        DeliveryHub.current = delivery
        return delivery
    }

    /// Opens the shared database and builds delivery's protocol stack (store, MessageStore, MessageSender,
    /// EnvelopeProcessor), the socket's coordinator and the attachment downloader. Runs on the model's first trigger.
    private func parts(
        credential: DeviceCredential,
        client: MsgrClient,
        hooks: DeliveryModel.Hooks
    ) throws -> DeliveryModel.Parts {
        let database = try database.database()
        let store = MsgrSignalProtocolStore(database: database, keychain: keychain)
        let messages = MessageStore(database: database, attachmentFiles: attachmentFiles)
        let preferences = preferences
        let processor = EnvelopeProcessor(
            store: store,
            messages: messages,
            sender: MessageSender(
                store: store,
                messages: messages,
                client: client,
                preferences: { preferences.current() },
                transport: attachmentTransport,
                attachmentStore: attachmentStore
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
            onReplaced: hooks.onReplaced,
            onAttachmentAcked: hooks.onAttachmentAcked
        )
        return DeliveryModel.Parts(
            coordinator: coordinator,
            messages: messages,
            downloader: AttachmentDownloader(
                messages: messages,
                client: client,
                transport: attachmentTransport,
                store: attachmentStore,
                claims: attachmentDownloads
            )
        )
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
}
