import Foundation

/// MSGR-23.6-IOS (docs/content-schema.md "Story replies and reactions"): a text's optional `storyContext` names the
/// story it privately replies to; a reaction's optional `story: true` makes its target (`targetTimestamp`,
/// `targetAuthorAci`) a story instead of a message. Both are optional FIELDS on existing kinds, sorted like every other
/// key, so a client that predates them still reads the text / reaction. iOS is their single send-side owner.
public extension ContentDocument {
    /// The story a text replies to: its author's aci (a lowercase UUID) and its content timestamp. On the wire
    /// `{"authorAci":"…","timestamp":<ms>}`.
    struct StoryContext: Codable, Equatable, Sendable {
        public let authorAci: String
        public let timestamp: Int64

        public init(authorAci: String, timestamp: Int64) {
            self.authorAci = authorAci
            self.timestamp = timestamp
        }

        /// The context with its aci lowercased, or nil when the aci is not a UUID (the whole text is then Unsupported:
        /// a reply never lands as a plain text naming a story nobody can find).
        var validated: StoryContext? {
            guard let uuid = UUID(uuidString: authorAci) else { return nil }
            return StoryContext(authorAci: uuid.uuidString.lowercased(), timestamp: timestamp)
        }
    }
}
