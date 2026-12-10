import Foundation

/// What the viewer asks the shell to fetch for a photo or video story: the stored remote pointer, unread here.
public struct StoryMediaRequest: Equatable, Sendable {
    public let authorAci: String
    public let timestamp: Int64
    public let pointerJSON: String

    public init(authorAci: String, timestamp: Int64, pointerJSON: String) {
        self.authorAci = authorAci
        self.timestamp = timestamp
        self.pointerJSON = pointerJSON
    }
}

/// Why a story's media could not be shown. A download failure never reached decryption; a decrypt failure (digest or
/// tag) left no plaintext behind. Both read "Couldn't load this story" and move on after 5 s.
public enum StoryMediaFailure: Error, Equatable, Sendable {
    case download
    case decrypt
    case localPhoto
    case localVideo
}

/// Why a story reply or reaction was not sent (MSGR-23.6-IOS): the viewer keeps the typed reply in that case.
public enum StoryReplyFailure: Error, Equatable, Sendable {
    case unavailable
}

/// The viewer's only ways out of MsgrStoriesFeature (MSGR-23.12-IOS), filled by the shell: this module never imports
/// MsgrAPI or MsgrProtocol, so it cannot reach the network itself. Viewing sends nothing to an author; the ONLY sends
/// are an explicit Send or React (MSGR-23.6-IOS), through `sendReply` / `sendReaction`, to the author's 1:1 only.
public struct StoryViewerSeams: Sendable {
    /// Downloads, digest-checks and decrypts `request`'s file through the attachment path, returning a protected temp
    /// file the viewer later hands to `releaseMedia`. Throws `StoryMediaFailure`.
    public var loadMedia: @Sendable (StoryMediaRequest) async throws -> URL
    /// Opens an own video's encrypted local copy for playback. Its temporary file uses the same release path.
    public var loadOwnVideo: @Sendable (String) async throws -> URL
    /// Deletes a temp file `loadMedia` returned.
    public var releaseMedia: @Sendable (URL) -> Void
    /// Opens the 1:1 conversation with the author (More options › Go to chat).
    public var goToChat: @MainActor @Sendable (String) -> Void
    /// Hands a confirmed https link to the system browser.
    public var openExternalURL: @MainActor @Sendable (URL) -> Void
    /// Send (MSGR-23.6-IOS): one 1:1 text with `storyContext` to the story's author — (author aci, story timestamp,
    /// body). Private for a group story too.
    public var sendReply: @Sendable (String, Int64, String) async throws -> Void
    /// React ❤️ / 😂 / 🔥 (MSGR-23.6-IOS): one reaction with `story: true` to the story's author — (author aci, story
    /// timestamp, emoji).
    public var sendReaction: @Sendable (String, Int64, String) async throws -> Void

    public init(
        loadMedia: @escaping @Sendable (StoryMediaRequest) async throws -> URL,
        releaseMedia: @escaping @Sendable (URL) -> Void,
        goToChat: @escaping @MainActor @Sendable (String) -> Void,
        openExternalURL: @escaping @MainActor @Sendable (URL) -> Void,
        sendReply: @escaping @Sendable (String, Int64, String) async throws -> Void = { _, _, _ in
            throw StoryReplyFailure.unavailable
        },
        sendReaction: @escaping @Sendable (String, Int64, String) async throws -> Void = { _, _, _ in
            throw StoryReplyFailure.unavailable
        },
        loadOwnVideo: @escaping @Sendable (String) async throws -> URL = { _ in throw StoryMediaFailure.localVideo }
    ) {
        self.loadMedia = loadMedia
        self.loadOwnVideo = loadOwnVideo
        self.releaseMedia = releaseMedia
        self.goToChat = goToChat
        self.openExternalURL = openExternalURL
        self.sendReply = sendReply
        self.sendReaction = sendReaction
    }

    /// No shell: media never loads, nothing opens, nothing is sent.
    public static let unavailable = StoryViewerSeams(
        loadMedia: { _ in throw StoryMediaFailure.download },
        releaseMedia: { _ in },
        goToChat: { _ in },
        openExternalURL: { _ in }
    )
}
