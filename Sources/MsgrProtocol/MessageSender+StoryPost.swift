import Foundation
import MsgrCore
import MsgrStorage

/// MSGR-23.14-IOS: posting a story — the SINGLE executable owner of the story send path. The group, custom-list and
/// media pieces reuse `postStory(_:to:)` (or `sendStory`) rather than re-implementing any of it:
/// - the story document serializer: `ContentDocument.Story.encoded()`, the cross-client fixed field order of the
///   `story-text` vector in docs/content-schema.md, encoded ONCE per post so every recipient gets the same bytes;
/// - envelope type `story` (`EnvelopeProcessor.storyType`) on every item of every batch, which is what the receive
///   side keys on (a story document in any other envelope type is only recorded);
/// - a 409 / 410 device mismatch is handled exactly as for messages: `submit`'s one retry after `correctDeviceList`
///   (extra / stale sessions archived, the missing / stale devices' bundles fetched, re-encrypted for the new set);
/// - success and failure: every recipient is attempted; the post succeeds only when every batch was accepted, else
///   the FIRST failure is thrown (the composer keeps its content and says "Couldn't post").
///
/// "My story" (`sendStory`) goes to every aci with an accepted, unblocked direct conversation
/// (`MessageStore.storyAudience`): never a message request, a blocked peer, a group, Note to Self or this account.
/// Decision recorded here for MSGR-23.15-IOS to revisit: no own-device `sentSync` copy is sent — the spec is silent and
/// a posted story has no own receive path on iOS (MessageSenderStoryTests). Nothing is stored and nothing logs.
public extension MessageSender {
    /// Posts a text story (`text`, plus an optional https `link`) to My story and returns its timestamp. A text whose
    /// background or font is outside `StoryRules`, or a link that is not https, is `.invalidStory` and nothing is sent.
    @discardableResult
    func sendStory(text: ContentDocument.StoryText, link: String? = nil) async throws(MessageSendFailure) -> Int64 {
        let local = try localAddress()
        let recipients = try storage { try messages.storyAudience(excludingAci: local.name) }
        let timestamp = nextTimestamp()
        guard let story = ContentDocument.Story(timestamp: timestamp, text: text, linkURL: link) else {
            throw .invalidStory
        }
        try await postStory(story, to: recipients)
        return timestamp
    }

    /// Sends the prebuilt `story` to each of `recipients` (acis, any case; duplicates sent once) as envelope type
    /// `story`, one `PUT /messages/{aci}` batch each with the single 409 / 410 retry. Throws the first failure after
    /// every recipient was attempted.
    func postStory(_ story: ContentDocument.Story, to recipients: [String]) async throws(MessageSendFailure) {
        let encoded = story.encoded()
        var seen = Set<String>()
        var failure: MessageSendFailure?
        for recipient in recipients.map({ $0.lowercased() }) where seen.insert(recipient).inserted {
            do throws(MessageSendFailure) {
                try await submit(
                    encoded: encoded,
                    timestamp: story.timestamp,
                    to: recipient,
                    envelopeType: EnvelopeProcessor.storyType
                )
            } catch {
                failure = failure ?? error
            }
        }
        if let failure {
            throw failure
        }
    }
}
