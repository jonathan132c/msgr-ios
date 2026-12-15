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
        // MSGR-33.15-IOS: a 1:1 groupDisband is recorded for confirmation before any conversation routing, so it
        // never reaches the sender's 1:1 chat (EnvelopeProcessor+GroupDisband.swift).
        if envelope.groupId == nil {
            if let disband = try groupDisband(document, envelope: envelope, receivedAt: receivedAt, context: context) {
                return disband
            }
            // MSGR-33.10-IOS: a peer's screenshotPolicy is applied here too, never routed to a conversation row.
            if let policy = try screenshotPolicy(
                document, envelope: envelope, receivedAt: receivedAt, context: context
            ) {
                return policy
            }
            // MSGR-33.16-IOS: a peer device's lock report is applied here too, never routed to a conversation row.
            return try screenshotLock(document, envelope: envelope, receivedAt: receivedAt, context: context)
        }
        // MSGR-33.16-IOS: a lock report is 1:1 only; one tagged for a group records its guid, never an Unsupported row.
        if case .screenshotLock = document {
            try messages.markProcessed(guid: envelope.guid, receivedAt: receivedAt, context: context)
            return .recordedOnly
        }
        return nil
    }

    /// Before generic conversation/group/call routing: a malformed story also records only its guid. MSGR-23.15-IOS:
    /// a story that arrived through a group's send path (groupId-tagged, sender-key decrypted under that group's
    /// distribution id) must name that same group in its `groupId`; one naming another group, or none, is malformed.
    func receiveStory(
        _ document: ContentDocument, envelope: IncomingEnvelope, receivedAt: Int64, context: StoreContext
    ) throws -> Decrypted {
        let content: NewStory? = if case let .story(story) = document, Self.namesItsGroup(story, envelope) {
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

    /// True for a 1:1 story (no relay tag) and for a group-tagged one whose `groupId` names the tagged group.
    private static func namesItsGroup(_ story: ContentDocument.Story, _ envelope: IncomingEnvelope) -> Bool {
        guard let tagged = envelope.groupId else { return true }
        return tagged.lowercased() == story.groupId
    }
}
