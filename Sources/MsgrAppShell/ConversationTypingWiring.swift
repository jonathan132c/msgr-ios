import Foundation
import MsgrConversationFeature
import MsgrCore
import MsgrProtocol

/// The conversation screen's typing seam over MsgrProtocol's ONE `TypingState` (MSGR-22.4-IOS): the same instance the
/// live `EnvelopeProcessor` feeds and the Chats tab reads (`AppEnvironment.typing`), so a conversation's typing row and
/// its chat-list row can never disagree — a group's typers reach the open group too.
///
/// Each update is the open conversation's live typers (first names via MSGR-6.9-IOS's `GroupMemberNames.firstName`,
/// "Unknown" without a name) and their newest `started`, or nil while nobody types; an unchanged value is not repeated.
/// Expiry (15 s), `stopped` and a landed message are the state's own; the Typing indicators preference is NOT applied
/// here — incoming typing stays displayed in the conversation (MSGR-4.8-IOS), only the chat-list rows hide it (the
/// ticket's "no row shows typing"). No aci crosses into MsgrConversationFeature.
struct LiveConversationTyping: ConversationTypingObserving {
    let state: TypingState
    /// The name this device knows for `aci` in `conversationID`, or nil.
    let memberName: @Sendable (_ conversationID: String, _ aci: String) -> String?

    func typingUpdates(conversationID: String) -> AsyncStream<ConversationTyping?> {
        let state = state
        let memberName = memberName
        let feed = TypingChangeFeed(state: state)
        let last = LastTyping()
        // Consumer-driven (TypingChangeFeed): no task outlives the conversation screen's own iteration. The outer
        // optional ends the stream; an unchanged value is skipped.
        return AsyncStream<ConversationTyping?>(unfolding: { () async -> ConversationTyping?? in
            while await feed.next() {
                let typers = await state.typers(conversationID: conversationID)
                let value = Self.typing(typers, conversationID: conversationID, memberName: memberName)
                if await last.replace(with: value) {
                    return .some(value)
                }
            }
            return nil
        })
    }

    /// The value last yielded, so an unchanged one is not repeated.
    private actor LastTyping {
        private var last: ConversationTyping??

        /// Records `value` and answers whether it differs from the last one yielded.
        func replace(with value: ConversationTyping?) -> Bool {
            guard last != .some(value) else { return false }
            last = .some(value)
            return true
        }
    }

    /// What the conversation screen shows for `typers` (start order): their first names and newest `started`, or nil.
    static func typing(
        _ typers: [TypingState.Typer],
        conversationID: String,
        memberName: (_ conversationID: String, _ aci: String) -> String?
    ) -> ConversationTyping? {
        guard let newest = typers.map(\.lastStartedAt).max() else { return nil }
        return ConversationTyping(
            firstNames: typers.map { GroupMemberNames.firstName(memberName(conversationID, $0.aci)) },
            lastStartedAt: newest
        )
    }
}

extension AppEnvironment {
    /// The conversation screen's typing seam over this process's `typing` state and the group roster's names.
    func makeConversationTyping() -> LiveConversationTyping {
        LiveConversationTyping(state: typing, memberName: typingMemberName())
    }
}
