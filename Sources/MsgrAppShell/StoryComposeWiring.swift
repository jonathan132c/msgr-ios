import Foundation
import MsgrAPI
import MsgrProtocol
import MsgrStorage
import MsgrStoriesFeature

extension AppEnvironment {
    /// The text-story composer's seam (MSGR-23.14-IOS) for `credential`'s account: Post goes through
    /// `StoryPostSender` (MsgrProtocol's `sendStory`, the one story send path). A DEBUG UI-test launch records the
    /// post in `UITestStoryPosts` instead (or fails it, `-msgr-ui-test-story-post fail`) and never reaches the
    /// network; without a credential nothing is posted. `client` replaces the authenticated relay client (tests).
    func makeStoryComposeSeams(credential: DeviceCredential?, client: MsgrClient? = nil) -> StoryComposeSeams {
        let sender = StoryPostSender(resolve: storyMessageSender(credential: credential, client: client))
        return StoryComposeSeams { payload in try await sender.post(payload) }
    }

    /// ONE lazily built `MessageSender` over the shared database for the story sends (the viewer's Send / React and the
    /// composer's Post); nil in a DEBUG UI-test launch or without a credential.
    func storyMessageSender(
        credential: DeviceCredential?, client: MsgrClient?
    ) -> (@Sendable () throws -> MessageSender)? {
        #if DEBUG
            if UITestLaunchMode.isActive() {
                return nil
            }
        #endif
        guard let credential else { return nil }
        let database = database
        let keychain = keychain
        let baseURL = baseURL
        let preferences = preferences
        let profiles = profiles
        let transport = attachmentTransport
        let attachmentStore = attachmentStore
        return {
            let opened = try database.database()
            return MessageSender(
                store: MsgrSignalProtocolStore(database: opened, keychain: keychain),
                messages: MessageStore(
                    database: opened, attachmentFiles: EncryptedAttachmentFileRemover(store: attachmentStore)
                ),
                client: client ?? MsgrClient(baseURL: baseURL, credential: credential),
                preferences: { preferences.current() },
                localProfileKey: { profiles.localProfileKey(for: credential) },
                transport: transport,
                attachmentStore: attachmentStore
            )
        }
    }
}

/// The composer's Post (MSGR-23.14-IOS) over ONE lazily built `MessageSender`: the payload becomes one text story
/// sent to My story by `MessageSender.sendStory`, unchanged. With no sender (no credential) it throws; in a DEBUG
/// UI-test launch it records (or scripts the failure of) the post in `UITestStoryPosts` and never reaches the network.
/// Nothing here logs.
actor StoryPostSender {
    private let resolve: (@Sendable () throws -> MessageSender)?
    private var sender: MessageSender?

    init(resolve: (@Sendable () throws -> MessageSender)?) {
        self.resolve = resolve
    }

    func post(_ payload: StoryComposePayload) async throws {
        #if DEBUG
            if resolve == nil, UITestLaunchMode.isActive() {
                try UITestStoryPosts.post(payload)
                return
            }
        #endif
        let text = ContentDocument.StoryText(body: payload.body, background: payload.background, font: payload.font)
        try await current().sendStory(text: text, link: payload.link)
    }

    private func current() throws -> MessageSender {
        if let sender {
            return sender
        }
        guard let resolve else { throw StoryPostFailure.unavailable }
        let built = try resolve()
        sender = built
        return built
    }
}
