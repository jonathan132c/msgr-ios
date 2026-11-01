import MsgrProtocol
import MsgrStorage

extension DeliveryModel {
    struct Parts: Sendable {
        let coordinator: DeliveryCoordinator
        let messages: MessageStore
        /// The profile lifecycle, retried when unavailable.
        var profiles: ProfileHub.Parts?
        /// Downloads attachments after envelope acknowledgement.
        var downloader: AttachmentDownloader?
        /// MSGR-7.5-IOS: sends the store-only account-state changes (Delete for me, folders, privacy toggles) to this
        /// account's other devices; started when the parts are built, observing the encrypted store.
        var accountState: AccountStatePublisher?

        init(
            coordinator: DeliveryCoordinator,
            messages: MessageStore,
            profiles: ProfileHub.Parts? = nil,
            downloader: AttachmentDownloader? = nil,
            accountState: AccountStatePublisher? = nil
        ) {
            self.coordinator = coordinator
            self.messages = messages
            self.profiles = profiles
            self.downloader = downloader
            self.accountState = accountState
        }
    }
}
