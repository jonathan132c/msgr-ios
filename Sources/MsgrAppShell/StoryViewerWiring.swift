import Foundation
import MsgrAPI
import MsgrProtocol
import MsgrStorage
import MsgrStoriesFeature
import Observation
#if canImport(UIKit)
    import UIKit
#endif

/// The story viewer's photo / video path (MSGR-23.12-IOS) over MSGR-5.5-IOS's attachment pipeline: the presigned
/// download, then `EncryptedAttachmentStore.ingest`, which checks the pointer's digest BEFORE decrypting and deletes a
/// partial file, then one protected temp file for the viewer. The re-sealed copy is deleted at once (its per-file key
/// lives only in memory here, and stories add no stored format), and the temp file when the story stops showing.
/// A download failure never reaches `ingest`. Nothing here logs.
struct StoryMediaLoader: Sendable {
    let client: MsgrClient
    let transport: any AttachmentObjectTransport
    let store: EncryptedAttachmentStore

    func load(_ request: StoryMediaRequest) async throws(StoryMediaFailure) -> URL {
        guard let pointer = ContentDocument.storyAttachment(pointerJSON: request.pointerJSON) else {
            throw .decrypt
        }
        let downloaded: URL
        do {
            let url = try await client.attachmentDownloadURL(attachmentId: pointer.attachmentId)
            downloaded = try await transport.get(from: url)
        } catch {
            throw .download
        }
        defer { try? FileManager.default.removeItem(at: downloaded) }
        do {
            let file = try store.ingest(
                transportCiphertextAt: downloaded, transportKey: pointer.key, transportNonce: pointer.nonce,
                digest: pointer.digest
            )
            defer { try? store.delete(fileID: file.fileID) }
            return try store.exportProtectedTemp(file, fileName: Self.fileName(contentType: pointer.contentType))
        } catch {
            throw .decrypt
        }
    }

    func release(_ url: URL) {
        store.closeTemp(url)
    }

    /// A name whose extension lets AVFoundation / ImageIO recognise the decrypted temp file.
    static func fileName(contentType: String) -> String {
        switch contentType.lowercased() {
        case "video/mp4": "story.mp4"
        case "video/quicktime": "story.mov"
        case "image/png": "story.png"
        case "image/gif": "story.gif"
        case "image/heic": "story.heic"
        default: contentType.lowercased().hasPrefix("video/") ? "story.mp4" : "story.jpg"
        }
    }
}

/// More options › Go to chat's hand-off to the tab view (the notification-tap precedent): the viewer's seam resolves
/// the author's 1:1 conversation, and `MainTabView` selects Chats and pushes it.
@MainActor
@Observable
final class StoryChatRoute {
    static let shared = StoryChatRoute()
    private(set) var pendingConversationID: String?

    func open(_ conversationID: String) {
        pendingConversationID = conversationID
    }

    /// The pending conversation, cleared.
    func consume() -> String? {
        defer { pendingConversationID = nil }
        return pendingConversationID
    }
}

extension AppEnvironment {
    /// The viewer's seams for `credential`'s account: the attachment path above (a DEBUG UI-test launch serves
    /// generated media instead and never reaches the network), Go to chat through `StoryChatRoute`, and links through
    /// the system browser (a UI-test launch records them in `UITestOpenURLProbe`).
    /// `client` replaces the authenticated relay client (tests inject a stubbed one).
    /// MSGR-23.6-IOS: Send and React go through `StoryReplySender` (MsgrProtocol's `sendStoryReply` /
    /// `sendStoryReaction`, one 1:1 document to the author); a UI-test launch records them in `UITestStoryReplies`
    /// instead and never reaches the network; without a credential nothing is sent.
    func makeStoryViewerSeams(credential: DeviceCredential?, client: MsgrClient? = nil) -> StoryViewerSeams {
        let media = makeStoryMedia(credential: credential, client: client)
        let replies = makeStoryReplies(credential: credential, client: client)
        let database = database
        return StoryViewerSeams(
            loadMedia: { request in try await media.load(request) },
            releaseMedia: { media.release($0) },
            goToChat: { author in
                Task {
                    let id = await Task.detached {
                        try? StoryStore(database: database.database()).directConversationID(authorAci: author)
                    }.value
                    if let id {
                        StoryChatRoute.shared.open(id)
                    }
                }
            },
            openExternalURL: { url in Self.openStoryLink(url) },
            sendReply: { author, timestamp, body in
                try await replies.reply(authorAci: author, storyTimestamp: timestamp, body: body)
            },
            sendReaction: { author, timestamp, emoji in
                try await replies.react(authorAci: author, storyTimestamp: timestamp, emoji: emoji)
            }
        )
    }

    private func makeStoryReplies(credential: DeviceCredential?, client: MsgrClient?) -> StoryReplySender {
        #if DEBUG
            if UITestLaunchMode.isActive() {
                return StoryReplySender(resolve: nil)
            }
        #endif
        guard let credential else { return StoryReplySender(resolve: nil) }
        let database = database
        let keychain = keychain
        let baseURL = baseURL
        let preferences = preferences
        let profiles = profiles
        let transport = attachmentTransport
        let attachmentStore = attachmentStore
        return StoryReplySender {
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

    private func makeStoryMedia(credential: DeviceCredential?, client: MsgrClient?) -> StoryMediaSource {
        #if DEBUG
            if UITestLaunchMode.isActive() {
                return StoryMediaSource(store: attachmentStore, live: nil)
            }
        #endif
        let live = credential.map {
            StoryMediaLoader(
                client: client ?? MsgrClient(baseURL: baseURL, credential: $0), transport: attachmentTransport,
                store: attachmentStore
            )
        }
        return StoryMediaSource(store: attachmentStore, live: live)
    }

    @MainActor
    static func openStoryLink(_ url: URL) {
        #if DEBUG
            if UITestLaunchMode.isActive() {
                UITestOpenURLProbe.record(url)
                return
            }
        #endif
        #if canImport(UIKit)
            UIApplication.shared.open(url)
        #endif
    }
}

/// The viewer's Send / React (MSGR-23.6-IOS) over ONE lazily built `MessageSender`: a reply is one 1:1 text with
/// `storyContext`, a reaction one `story: true` reaction, each to the story's author only (`MessageSender+Stories`).
/// With no sender (no credential) it throws; in a DEBUG UI-test launch it records the send in `UITestStoryReplies` and
/// never reaches the network. Nothing here logs.
actor StoryReplySender {
    private let resolve: (@Sendable () throws -> MessageSender)?
    private var sender: MessageSender?

    init(resolve: (@Sendable () throws -> MessageSender)?) {
        self.resolve = resolve
    }

    func reply(authorAci: String, storyTimestamp: Int64, body: String) async throws {
        #if DEBUG
            if resolve == nil, UITestLaunchMode.isActive() {
                UITestStoryReplies.record("reply:\(body)")
                return
            }
        #endif
        try await current().sendStoryReply(authorAci: authorAci, storyTimestamp: storyTimestamp, body: body)
    }

    func react(authorAci: String, storyTimestamp: Int64, emoji: String) async throws {
        #if DEBUG
            if resolve == nil, UITestLaunchMode.isActive() {
                UITestStoryReplies.record("react:\(emoji)")
                return
            }
        #endif
        try await current().sendStoryReaction(authorAci: authorAci, storyTimestamp: storyTimestamp, emoji: emoji)
    }

    private func current() throws -> MessageSender {
        if let sender {
            return sender
        }
        guard let resolve else { throw StoryReplyFailure.unavailable }
        let built = try resolve()
        sender = built
        return built
    }
}

/// The live loader, or — DEBUG UI-test launches only — generated fixture media sealed into the throwaway store.
struct StoryMediaSource: Sendable {
    let store: EncryptedAttachmentStore
    let live: StoryMediaLoader?

    func load(_ request: StoryMediaRequest) async throws(StoryMediaFailure) -> URL {
        if let live {
            return try await live.load(request)
        }
        #if DEBUG
            if UITestLaunchMode.isActive() {
                return try UITestStoryMedia.load(request, store: store)
            }
        #endif
        throw .download
    }

    func release(_ url: URL) {
        store.closeTemp(url)
    }
}
