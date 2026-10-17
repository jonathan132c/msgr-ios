import Foundation
import MsgrAPI
import MsgrProtocol
import MsgrRegistration
import MsgrStorage

extension AppEnvironment {
    /// The launch block-list reconcile (MSGR-5.7-IOS): `GET /accounts/blocks`, then the local block flags are made to
    /// match it (server wins). Best-effort and off the main actor: a failure (offline, locked store) leaves the flags
    /// as they were until the next launch. A DEBUG UI-test launch never runs it (no network). Returns the task, or nil
    /// when it did not start.
    @discardableResult
    func reconcileBlocks(credential: DeviceCredential) -> Task<Void, Never>? {
        #if DEBUG
            if UITestLaunchMode.isActive() {
                return nil
            }
        #endif
        let launchDatabase = database
        let keychain = keychain
        let preferences = preferences
        let client = MsgrClient(baseURL: baseURL, credential: credential)
        return Task.detached(priority: .utility) {
            guard let database = try? launchDatabase.database() else { return }
            let messages = MessageStore(database: database)
            let actions = ConversationRequestActions(
                client: client,
                messages: messages,
                conversations: ConversationStore(database: database),
                sender: MessageSender(
                    store: MsgrSignalProtocolStore(database: database, keychain: keychain),
                    messages: messages,
                    client: client,
                    preferences: { preferences.current() }
                )
            )
            try? await actions.reconcileBlocks()
        }
    }
}
