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
}

/// The viewer's only ways out of MsgrStoriesFeature (MSGR-23.12-IOS), filled by the shell: this module never imports
/// MsgrAPI or MsgrProtocol, so it can neither reach the network nor send anything to an author.
public struct StoryViewerSeams: Sendable {
    /// Downloads, digest-checks and decrypts `request`'s file through the attachment path, returning a protected temp
    /// file the viewer later hands to `releaseMedia`. Throws `StoryMediaFailure`.
    public var loadMedia: @Sendable (StoryMediaRequest) async throws -> URL
    /// Deletes a temp file `loadMedia` returned.
    public var releaseMedia: @Sendable (URL) -> Void
    /// Opens the 1:1 conversation with the author (More options › Go to chat).
    public var goToChat: @MainActor @Sendable (String) -> Void
    /// Hands a confirmed https link to the system browser.
    public var openExternalURL: @MainActor @Sendable (URL) -> Void

    public init(
        loadMedia: @escaping @Sendable (StoryMediaRequest) async throws -> URL,
        releaseMedia: @escaping @Sendable (URL) -> Void,
        goToChat: @escaping @MainActor @Sendable (String) -> Void,
        openExternalURL: @escaping @MainActor @Sendable (URL) -> Void
    ) {
        self.loadMedia = loadMedia
        self.releaseMedia = releaseMedia
        self.goToChat = goToChat
        self.openExternalURL = openExternalURL
    }

    /// No shell: media never loads, nothing opens.
    public static let unavailable = StoryViewerSeams(
        loadMedia: { _ in throw StoryMediaFailure.download },
        releaseMedia: { _ in },
        goToChat: { _ in },
        openExternalURL: { _ in }
    )
}
