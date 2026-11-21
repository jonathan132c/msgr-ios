import Foundation

/// What the composer asks the shell to post (MSGR-23.14-IOS): the text story's wire values, unvalidated here beyond
/// the composer's own rules — the send path re-validates them (`ContentDocument.Story`).
public struct StoryComposePayload: Equatable, Sendable {
    public let body: String
    /// A `StoryRules.backgrounds` wire id, e.g. `#3E6B14`.
    public let background: String
    /// A `StoryRules.fonts` wire id: `display`, `body` or `mono`.
    public let font: String
    /// An https link, or nil.
    public let link: String?

    public init(body: String, background: String, font: String, link: String?) {
        self.body = body
        self.background = background
        self.font = font
        self.link = link
    }
}

/// Why a post did not go out: the composer keeps its content and says "Couldn't post. Check your connection."
public enum StoryPostFailure: Error, Equatable, Sendable {
    case unavailable
}

/// The composer's only way out of MsgrStoriesFeature, filled by the shell (the `StoryViewerSeams` precedent): this
/// module never imports MsgrAPI or MsgrProtocol, so it cannot reach the network itself. `post` returns only after every
/// recipient accepted the story and throws otherwise.
public struct StoryComposeSeams: Sendable {
    public var post: @Sendable (StoryComposePayload) async throws -> Void

    public init(post: @escaping @Sendable (StoryComposePayload) async throws -> Void) {
        self.post = post
    }

    /// No shell: nothing is ever posted.
    public static let unavailable = StoryComposeSeams { _ in throw StoryPostFailure.unavailable }
}
