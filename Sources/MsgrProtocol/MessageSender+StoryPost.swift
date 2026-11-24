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
/// - success and failure: every recipient is attempted, at most `storyFanOutWidth` (4) at once (MSGR-11.174-IOS); the
///   post succeeds only when every batch was accepted, else the FIRST failure in audience order is thrown (the
///   composer keeps its content and says "Couldn't post").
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
    /// `story`, one `PUT /messages/{aci}` batch each with the single 409 / 410 retry. MSGR-11.174-IOS: at most
    /// `storyFanOutWidth` recipients are in flight at once, so on a degraded network the wait grows with
    /// audience / width timeouts rather than audience × timeout. Every recipient is still attempted; once all have
    /// finished, the failure of the EARLIEST recipient in `recipients` order is thrown, whichever finished first.
    ///
    /// The overlap is safe: each child re-enters this actor only through `submit`, whose synchronous encrypt and
    /// bundle steps each own one database transaction (the interleaving a text to one peer and a receipt to another
    /// already have), and the recipients are deduplicated, so no two children ever touch the same session.
    func postStory(_ story: ContentDocument.Story, to recipients: [String]) async throws(MessageSendFailure) {
        let encoded = story.encoded()
        let timestamp = story.timestamp
        var seen = Set<String>()
        let unique = recipients.map { $0.lowercased() }.filter { seen.insert($0).inserted }
        let failures = await withTaskGroup(of: StoryAttempt.self) { group in
            var failures: [StoryAttempt] = []
            for (index, recipient) in unique.enumerated() {
                if index >= Self.storyFanOutWidth, let finished = await group.next(), finished.failure != nil {
                    failures.append(finished)
                }
                group.addTask {
                    await StoryAttempt(
                        index: index,
                        failure: self.storyFailure(encoded: encoded, timestamp: timestamp, to: recipient)
                    )
                }
            }
            for await finished in group where finished.failure != nil {
                failures.append(finished)
            }
            return failures
        }
        if let failure = failures.min(by: { $0.index < $1.index })?.failure {
            throw failure
        }
    }
}

extension MessageSender {
    /// How many story recipients `postStory` submits to at once (MSGR-11.174-IOS).
    static let storyFanOutWidth = 4

    /// One recipient's outcome: its position in the audience and its failure, nil when the batch was accepted.
    struct StoryAttempt: Sendable {
        let index: Int
        let failure: MessageSendFailure?
    }

    /// One recipient's submit, its failure returned rather than thrown (a typed throw cannot cross a task group).
    private func storyFailure(encoded: Data, timestamp: Int64, to recipient: String) async -> MessageSendFailure? {
        do throws(MessageSendFailure) {
            try await submit(
                encoded: encoded,
                timestamp: timestamp,
                to: recipient,
                envelopeType: EnvelopeProcessor.storyType
            )
            return nil
        } catch {
            return error
        }
    }
}
