import Foundation
import MsgrCore
import MsgrStorage

/// MSGR-23.15-IOS: posting a story to ONE group. It reuses the two owners it sits between rather than re-implementing
/// either:
/// - the story document is MSGR-23.14-IOS's `ContentDocument.Story` with `groupId` set to the group's lowercased id,
///   encoded once by its serializer (the fixed field order of docs/content-schema.md's story vectors);
/// - it leaves through MSGR-6.3-IOS's group send path (`submitGroup`): sender-key encrypted ONCE, ONE
///   `PUT /groups/{id}/messages` carrying the same bytes for every member device, the single 409 / 410 retry, keys
///   handed out first like a group text (`.distribute`) — but every batch item is envelope type `story`
///   (`EnvelopeProcessor.storyType`), the relay's story tag (24 h expiry, background wake), where a text's is
///   `ciphertext`. A receiver group-decrypts it because it is `groupId`-tagged (msgr-android's `GroupReceiver`, and
///   iOS's `EnvelopeProcessor` since this ticket) and admits it through its story gate.
///
/// No 1:1 story envelope is sent (no `postStory`, no `MessageStore.storyAudience`), and — the MSGR-23.14-IOS decision
/// this piece was asked to revisit, kept — no own-device `sentSync`: a posted story still has no own receive path on
/// iOS. Nothing is stored and nothing logs.
public extension MessageSender {
    /// Posts a text story (`text`, plus an optional https `link`) to the group `groupID` and returns its timestamp. A
    /// group this account does not hold as a member is `.conversationNotFound`, a text outside `StoryRules` or a link
    /// that is not https `.invalidStory`; either way nothing is sent.
    @discardableResult
    func sendGroupStory(
        text: ContentDocument.StoryText,
        link: String? = nil,
        groupID: String,
        groups: GroupStore
    ) async throws(MessageSendFailure) -> Int64 {
        guard let record = try storage({ try groups.group(id: groupID) }), record.membership == .member else {
            throw .conversationNotFound
        }
        let timestamp = nextTimestamp()
        guard let story = ContentDocument.Story(timestamp: timestamp, text: text, linkURL: link, groupId: record.id)
        else { throw .invalidStory }
        try await submitGroup(
            .story(story),
            timestamp: timestamp,
            record: record,
            groups: groups,
            keys: .distribute,
            envelopeType: EnvelopeProcessor.storyType
        )
        return timestamp
    }
}

extension MessageSender {
    /// The batch item type of every group text and typing (MSGR-6.3-IOS / MSGR-22.2-IOS); `submitGroup`'s default, so
    /// only a group story names another (`story`).
    static let groupEnvelopeType = "ciphertext"
}
