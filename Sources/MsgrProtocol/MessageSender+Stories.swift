import Foundation
import MsgrCore
import MsgrStorage

/// MSGR-23.6-IOS: a private reply or reaction to a story, from the story viewer (docs/content-schema.md "Story
/// replies and reactions").
///
/// Invariants:
/// - Each sends exactly ONE 1:1 document, to the story author's aci only (`submit(_:timestamp:to:)`, never the group
///   path) — for a group story too, so no other member learns of it. The author's direct conversation is the existing
///   one or, for a group author never messaged before, a new accepted one (this account's first write to them). A
///   pending request or a blocked author is refused (`.conversationNotAccepted`, nothing written or sent), as every
///   other interaction (`acceptedRecipient`).
/// - Local first: the outgoing row (the reply, or the "You reacted" Story reaction row) is written before the submit,
///   with the story's excerpt resolved in that transaction; a failed submit leaves it and throws. The account's other
///   devices then get their `sentSync` copy, which never fails the send.
/// - Nothing here logs.
public extension MessageSender {
    /// Sends `body` as a text with `storyContext` {`authorAci`, `storyTimestamp`} to the story's author and returns the
    /// stored row's id; the row is marked `sent` after the 2xx.
    @discardableResult
    func sendStoryReply(
        authorAci: String,
        storyTimestamp: Int64,
        body: String
    ) async throws(MessageSendFailure) -> String {
        let (conversationID, recipient) = try storyRecipient(authorAci)
        let timestamp = nextTimestamp()
        let story = InteractionTarget(timestamp: storyTimestamp, authorAci: recipient)
        let inserted = try storage {
            try messages.insertOutgoingStoryReply(
                conversationID: conversationID, body: body, timestamp: timestamp, story: story
            )
        }
        let document = ContentDocument.text(
            timestamp: timestamp,
            body: body,
            quote: nil,
            profileKey: localProfileKey(),
            expireTimerSeconds: inserted.timerSeconds,
            storyContext: ContentDocument.StoryContext(authorAci: recipient, timestamp: storyTimestamp)
        )
        try await submit(document, timestamp: timestamp, to: recipient)
        try storage { try messages.markSent(messageID: inserted.id) }
        await syncSent(document, to: recipient, timestamp: timestamp)
        return inserted.id
    }

    /// Sends a reaction with `story: true` naming the story (`targetTimestamp` = `storyTimestamp`, `targetAuthorAci` =
    /// its author) to the story's author, after recording this account's Story reaction row. `emoji` must be one
    /// reaction emoji (`ReactionEmoji`), else `.storage` and nothing is written or sent.
    func sendStoryReaction(
        authorAci: String,
        storyTimestamp: Int64,
        emoji: String
    ) async throws(MessageSendFailure) {
        guard ReactionEmoji.isValid(emoji) else { throw .storage }
        let (conversationID, recipient) = try storyRecipient(authorAci)
        let timestamp = nextTimestamp()
        let story = InteractionTarget(timestamp: storyTimestamp, authorAci: recipient)
        try storage {
            try messages.recordOwnStoryReaction(
                conversationID: conversationID, story: story, emoji: emoji, timestamp: timestamp
            )
        }
        let document = ContentDocument.reaction(
            timestamp: timestamp,
            target: ContentDocument.Target(timestamp: storyTimestamp, authorAci: recipient),
            emoji: emoji,
            remove: false,
            story: true
        )
        try await submit(document, timestamp: timestamp, to: recipient)
        await syncSent(document, to: recipient, timestamp: timestamp)
    }
}

extension MessageSender {
    /// The author's direct conversation (found or created accepted) and its peer, refused while pending or blocked.
    private func storyRecipient(_ authorAci: String) throws(MessageSendFailure) -> (String, String) {
        guard UUID(uuidString: authorAci) != nil else { throw .conversationNotFound }
        let conversationID = try storage { try messages.storyConversation(authorAci: authorAci) }
        return try (conversationID, acceptedRecipient(conversationID))
    }
}
