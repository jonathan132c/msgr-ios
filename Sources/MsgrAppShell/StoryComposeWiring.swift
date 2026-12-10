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
    ///
    /// MSGR-23.16-IOS: the custom lists live in the same database (`StoryListStore`): `lists` reads them, `listPeople`
    /// / `createList` go through `StoryListPeople` (opaque handles), and a list post is `MessageSender.sendListStory`.
    func makeStoryComposeSeams(credential: DeviceCredential?, client: MsgrClient? = nil) -> StoryComposeSeams {
        let database = database
        let makeLists: @Sendable () throws -> StoryListStore = { try StoryListStore(database: database.database()) }
        let ownAci = credential?.aci ?? ""
        let sender = StoryPostSender(
            resolve: storyMessageSender(credential: credential, client: client),
            makeGroups: { try GroupStore(database: database.database()) },
            makeLists: makeLists,
            makeMessages: { try MessageStore(database: database.database()) },
            ownAci: ownAci,
            recorder: OwnStoryRecorder(
                makeStore: { try StoryStore(database: database.database(), now: Self.storyNow) },
                now: Self.storyNow,
                attachmentStore: attachmentStore
            )
        )
        let people = StoryListPeople(ownAci: ownAci, makeLists: makeLists)
        return StoryComposeSeams(
            post: { payload in try await sender.post(payload) },
            groups: { try await sender.groups() },
            lists: { try await sender.lists() },
            listPeople: { try await people.people() },
            createList: { name, handles in try await people.createList(name: name, handles: handles) }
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
/// (one group send, never a 1:1 story envelope) or — MSGR-23.16-IOS — to its custom list by
/// `MessageSender.sendListStory` (the list's members still accepted and unblocked at post time). A payload with media
/// (MSGR-23.9-IOS) goes to `sendMediaStory` / `sendGroupMediaStory` / `sendListMediaStory` instead: one upload, the
/// same pointer to every recipient. With no sender (no credential) it throws; in a DEBUG UI-test launch it records (or
/// scripts the failure of) the post in `UITestStoryPosts` and never reaches the network. It also answers the Send to
/// card's groups and lists off the main actor. Nothing here logs.
actor StoryPostSender {
    private let resolve: (@Sendable () throws -> MessageSender)?
    private let makeGroups: @Sendable () throws -> GroupStore
    private let makeLists: @Sendable () throws -> StoryListStore
    private let makeMessages: @Sendable () throws -> MessageStore
    private let ownAci: String
    private let recorder: OwnStoryRecorder?
    private var sender: MessageSender?

    init(
        resolve: (@Sendable () throws -> MessageSender)?,
        makeGroups: @escaping @Sendable () throws -> GroupStore,
        makeLists: @escaping @Sendable () throws -> StoryListStore,
        makeMessages: @escaping @Sendable () throws -> MessageStore,
        ownAci: String,
        recorder: OwnStoryRecorder? = nil
    ) {
        self.resolve = resolve
        self.makeGroups = makeGroups
        self.makeLists = makeLists
        self.makeMessages = makeMessages
        self.ownAci = ownAci
        self.recorder = recorder
    }

    /// Sends `payload`, then — MSGR-23.17-IOS — records it as the account's own story (`OwnStoryRecorder`) for the My
    /// story card. A thrown send records nothing.
    func post(_ payload: StoryComposePayload) async throws {
        if let media = payload.media, media.kind == .video, let recorder {
            try await send(payload) { url, localOnly in
                await recorder.recordVideo(at: url, caption: payload.caption, localOnly: localOnly)
            }
            return
        }
        try await send(payload)
        recorder?.record(payload)
    }

    private func send(_ payload: StoryComposePayload, onPostedVideo: PostedStoryVideo? = nil) async throws {
        #if DEBUG
            if resolve == nil, UITestLaunchMode.isActive() {
                var recipients: [String]?
                if case let .list(id) = payload.audience {
                    guard let resolved = try listRecipients(id) else { throw StoryPostFailure.unavailable }
                    recipients = resolved
                }
                try UITestStoryPosts.post(payload, listRecipients: recipients)
                if let onPostedVideo, let media = payload.media, case let .file(url) = media.content {
                    guard await onPostedVideo(url, true) else { throw StoryPostFailure.unavailable }
                }
                return
            }
        #endif
        if let media = payload.media {
            try await postMedia(
                Self.attachmentSource(media), caption: payload.caption, audience: payload.audience,
                onPostedVideo: onPostedVideo
            )
            return
        }
        let text = ContentDocument.StoryText(body: payload.body, background: payload.background, font: payload.font)
        switch payload.audience {
        case .myStory:
            try await current().sendStory(text: text, link: payload.link)
        case let .group(id):
            let sender = try current()
            try await sender.sendGroupStory(text: text, link: payload.link, groupID: id, groups: makeGroups())
        case let .list(id):
            let sender = try current()
            try await sender.sendListStory(text: text, link: payload.link, listID: id, lists: makeLists())
        }
    }

    /// MSGR-23.9-IOS: a photo / video story — uploaded ONCE by MsgrProtocol (metadata stripped there) and the same
    /// pointer routed by audience exactly as a text story is.
    private func postMedia(
        _ source: OutgoingAttachmentSource, caption: String?, audience: StoryAudience, onPostedVideo: PostedStoryVideo?
    ) async throws {
        let sender = try current()
        switch audience {
        case .myStory:
            try await sender.sendMediaStory(source, caption: caption, onPostedVideo: onPostedVideo)
        case let .group(id):
            try await sender.sendGroupMediaStory(
                source, caption: caption, groupID: id, groups: makeGroups(), onPostedVideo: onPostedVideo
            )
        case let .list(id):
            try await sender.sendListMediaStory(
                source, caption: caption, listID: id, lists: makeLists(), onPostedVideo: onPostedVideo
            )
        }
    }

    /// The composer's plain-data media as the attachment path's source: never view-once, no file name.
    static func attachmentSource(_ media: StoryMedia) -> OutgoingAttachmentSource {
        let content: OutgoingAttachmentSource.Content = switch media.content {
        case let .data(data): .data(data)
        case let .file(url): .file(url)
        }
        return OutgoingAttachmentSource(
            content: content,
            contentType: media.contentType,
            fileName: nil,
            durationMs: media.durationMilliseconds,
            viewOnce: false
        )
    }

    /// The groups a story can go to (`GroupStore.storyAudiences`).
    func groups() throws -> [StoryGroupAudience] {
        try makeGroups().storyAudiences()
    }

    /// The stored custom lists (`StoryListStore.lists`).
    func lists() throws -> [StoryListAudience] {
        try makeLists().lists()
    }

    #if DEBUG
        /// Who a post to `listID` reaches, resolved exactly as `MessageSender.sendListStory` does — the stored members,
        /// then `MessageStore.storyAudience(limitedTo:excludingAci:)` — for the DEBUG UI-test recorder; nil for an
        /// unknown list.
        private func listRecipients(_ listID: String) throws -> [String]? {
            guard let members = try makeLists().members(listID: listID) else { return nil }
            return try makeMessages().storyAudience(limitedTo: members, excludingAci: ownAci)
        }
    #endif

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
