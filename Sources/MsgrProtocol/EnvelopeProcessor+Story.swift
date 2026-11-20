import LibSignalClient
import MsgrAPI
import MsgrStorage

extension EnvelopeProcessor {
    static let storyType = "story"

    /// What `decryptedContent` settles before any other routing, inside the envelope's transaction: a `story` envelope
    /// is received as a story; a story document in any other envelope type, and a blocked sender's envelope
    /// (MSGR-5.7-IOS), record only the guid. Nil: route the document normally.
    func settledBeforeRouting(
        _ document: ContentDocument, envelope: IncomingEnvelope, receivedAt: Int64, context: StoreContext
    ) throws -> Decrypted? {
        if envelope.type == Self.storyType {
            return try receiveStory(document, envelope: envelope, receivedAt: receivedAt, context: context)
        }
        if case .story = document {
            try messages.markProcessed(guid: envelope.guid, receivedAt: receivedAt, context: context)
            return .recordedOnly
        }
        if try messages.isBlocked(aci: envelope.sourceAci, context: context) {
            try messages.markProcessed(guid: envelope.guid, receivedAt: receivedAt, context: context)
            return .blocked
        }
        return nil
    }

    /// Before generic conversation/group/call routing: a malformed story also records only its guid.
    func receiveStory(
        _ document: ContentDocument, envelope: IncomingEnvelope, receivedAt: Int64, context: StoreContext
    ) throws -> Decrypted {
        let content: NewStory? = if case let .story(story) = document {
            story.storedContent
        } else {
            nil
        }
        return try .story(stories.receive(
            content,
            authorAci: envelope.sourceAci,
            guid: envelope.guid,
            receivedAt: receivedAt,
            context: context
        ))
    }
}
