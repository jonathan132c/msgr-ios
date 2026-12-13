import Foundation

/// Who wrote a quoted message, resolved inside storage so no aci reaches the UI.
public enum QuoteAuthor: String, Equatable, Sendable {
    /// This account: a message this device sent in this conversation has the quoted timestamp.
    case me
    /// The conversation's peer.
    case peer
    /// The quote claims an author that is neither the peer nor a message this device sent.
    case unknown
}

/// A quoted reply as the conversation screen shows it.
public struct QuotePreview: Equatable, Sendable {
    public let author: QuoteAuthor
    public let text: String?

    public init(author: QuoteAuthor, text: String?) {
        self.author = author
        self.text = text
    }
}
