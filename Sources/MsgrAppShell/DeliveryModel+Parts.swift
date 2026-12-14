import MsgrProtocol
import MsgrStorage

extension DeliveryModel {
    /// The coordinator's callbacks, routed back to the model.
    struct Hooks: Sendable {
        let afterDrain: @Sendable () async -> Void
        let onNewText: @Sendable (String) async -> Void
        let onReplaced: @Sendable () async -> Void
        /// A socket frame's attachment message was acked: its files may be downloaded.
        let onAttachmentAcked: @Sendable () async -> Void
        /// MSGR-19.5-IOS: a peer's reaction to this account's message was committed (DeliveryModel+Reactions.swift).
        var onReaction: @Sendable (ReactionNotice) async -> Void = { _ in }
        /// MSGR-32.8-IOS: the server closed the socket with 4403 (this device was unlinked).
        var onUnlinked: @Sendable () async -> Void = {}
    }

    /// What `makeParts` built.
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
        /// MSGR-32.4-IOS: the task that starts `accountState` (at once on the phone, after initial sync on a linked
        /// device); cancelled with the stack so a retired database is never observed.
        var accountStateStart: Task<Void, Never>?
        /// MSGR-20.8-IOS: this account's aci, so the in-app sound can recognise a mention of the own group member
        /// name; nil means no mention is recognised (a muted group then stays silent).
        var localAci: String?

        init(
            coordinator: DeliveryCoordinator,
            messages: MessageStore,
            profiles: ProfileHub.Parts? = nil,
            downloader: AttachmentDownloader? = nil,
            accountState: AccountStatePublisher? = nil,
            accountStateStart: Task<Void, Never>? = nil,
            localAci: String? = nil
        ) {
            self.coordinator = coordinator
            self.messages = messages
            self.profiles = profiles
            self.downloader = downloader
            self.accountState = accountState
            self.accountStateStart = accountStateStart
            self.localAci = localAci
        }

        /// Cancels the pending start, waits for it to finish, then stops observing the store (teardown: unlink,
        /// re-register). The wait is the invariant: a start already past its cancellation check (or the phone's,
        /// which has none) completes BEFORE `stop()`, so the retired database is never observed after sign-out. It
        /// is bounded: a cancelled wait on the initial-state feed ends at once.
        func stopAccountState() async {
            accountStateStart?.cancel()
            await accountStateStart?.value
            await accountState?.stop()
        }
    }
}
