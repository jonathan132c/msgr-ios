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

        init(
            coordinator: DeliveryCoordinator,
            messages: MessageStore,
            profiles: ProfileHub.Parts? = nil,
            downloader: AttachmentDownloader? = nil
        ) {
            self.coordinator = coordinator
            self.messages = messages
            self.profiles = profiles
            self.downloader = downloader
        }
    }
}
