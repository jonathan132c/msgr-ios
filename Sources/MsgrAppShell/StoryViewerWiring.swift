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
    func makeStoryViewerSeams(credential: DeviceCredential?, client: MsgrClient? = nil) -> StoryViewerSeams {
        let media = makeStoryMedia(credential: credential, client: client)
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
            openExternalURL: { url in Self.openStoryLink(url) }
        )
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
