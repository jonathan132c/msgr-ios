import Foundation
import MsgrAPI
import MsgrProtocol
import MsgrStorage
import MsgrStoriesFeature

extension AppEnvironment {
    /// The text-story composer's seam (MSGR-23.14-IOS) for `credential`'s account: Post goes through
    /// `StoryPostSender` (MsgrProtocol's `sendStory` for My story, `sendGroupStory` for a group — MSGR-23.15-IOS). A
    /// DEBUG UI-test launch records the post in `UITestStoryPosts` instead (or fails it, `-msgr-ui-test-story-post
    /// fail`) and never reaches the network; without a credential nothing is posted. The Send to card's groups are read
    /// from the shared database (`GroupStore.storyAudiences`), the same one the sender writes. `client` replaces the
    /// authenticated relay client (tests).
    func makeStoryComposeSeams(credential: DeviceCredential?, client: MsgrClient? = nil) -> StoryComposeSeams {
        let database = database
        let sender = StoryPostSender(
            resolve: storyMessageSender(credential: credential, client: client),
            makeGroups: { try GroupStore(database: database.database()) }
        )
        return StoryComposeSeams(
            post: { payload in try await sender.post(payload) },
            groups: { try await sender.groups() }
        )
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

/// The composer's Post (MSGR-23.14-IOS) over ONE lazily built `MessageSender`: the payload becomes one text story,
/// sent to My story by `MessageSender.sendStory` or — MSGR-23.15-IOS — to its group by `MessageSender.sendGroupStory`
/// (one group send, never a 1:1 story envelope). With no sender (no credential) it throws; in a DEBUG UI-test launch it
/// records (or scripts the failure of) the post in `UITestStoryPosts` and never reaches the network. It also answers
/// the Send to card's groups off the main actor. Nothing here logs.
actor StoryPostSender {
    private let resolve: (@Sendable () throws -> MessageSender)?
    private let makeGroups: @Sendable () throws -> GroupStore
    private var sender: MessageSender?

    init(resolve: (@Sendable () throws -> MessageSender)?, makeGroups: @escaping @Sendable () throws -> GroupStore) {
        self.resolve = resolve
        self.makeGroups = makeGroups
    }

    func post(_ payload: StoryComposePayload) async throws {
        #if DEBUG
            if resolve == nil, UITestLaunchMode.isActive() {
                try UITestStoryPosts.post(payload)
                return
            }
        #endif
        let text = ContentDocument.StoryText(body: payload.body, background: payload.background, font: payload.font)
        switch payload.audience {
        case .myStory:
            try await current().sendStory(text: text, link: payload.link)
        case let .group(id):
            let sender = try current()
            try await sender.sendGroupStory(text: text, link: payload.link, groupID: id, groups: makeGroups())
        }
    }

    /// The groups a story can go to (`GroupStore.storyAudiences`).
    func groups() throws -> [StoryGroupAudience] {
        try makeGroups().storyAudiences()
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
