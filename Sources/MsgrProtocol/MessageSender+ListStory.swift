import Foundation
import MsgrCore
import MsgrStorage

/// MSGR-23.16-IOS: posting a story to ONE custom list. It reuses MSGR-23.14-IOS's single owner of the story send path,
/// `postStory(_:to:)` — one `ContentDocument.Story` encoded once, envelope type `story` on every item, `submit`'s one
/// 409 / 410 retry, the first failure thrown — and adds only who it goes to: the list's stored members
/// (`StoryListStore.members`) re-checked at post time by `MessageStore.storyAudience(limitedTo:excludingAci:)`, the
/// same accepted / unblocked filter My story uses, so a member since blocked or now pending gets nothing. No own-device
/// `sentSync` (the MSGR-23.14-IOS decision), nothing stored, nothing logged.
public extension MessageSender {
    /// Posts a text story (`text`, plus an optional https `link`) to the custom list `listID` and returns its
    /// timestamp. An unknown list is `.conversationNotFound`, a text outside `StoryRules` or a link that is not https
    /// `.invalidStory`; either way nothing is sent.
    @discardableResult
    func sendListStory(
        text: ContentDocument.StoryText,
        link: String? = nil,
        listID: String,
        lists: StoryListStore
    ) async throws(MessageSendFailure) -> Int64 {
        let local = try localAddress()
        guard let members = try storage({ try lists.members(listID: listID) }) else {
            throw .conversationNotFound
        }
        let recipients = try storage { try messages.storyAudience(limitedTo: members, excludingAci: local.name) }
        let timestamp = nextTimestamp()
        guard let story = ContentDocument.Story(timestamp: timestamp, text: text, linkURL: link) else {
            throw .invalidStory
        }
        try await postStory(story, to: recipients)
        return timestamp
    }
}
