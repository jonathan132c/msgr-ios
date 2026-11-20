import Foundation
import MsgrChatsFeature
import MsgrCore
import MsgrProtocol
import MsgrStorage

/// The Chats tab's typing seam over MsgrProtocol's ONE `TypingState` (MSGR-22.4-IOS): the same instance the live
/// `EnvelopeProcessor` feeds (`AppEnvironment.typing`, handed to it in `makeDeliveryParts`), so the rows read exactly
/// what delivery decoded — no test-only feed in a production launch.
///
/// Every update is computed off the main actor: the Typing indicators preference (MSGR-4.8-IOS) is re-read and, while
/// it is off, nothing shows (every value is empty — the chat list hides incoming typing with the preference off, a
/// deliberate difference from the conversation screen, which still shows it); each typer's first name comes from
/// `memberName` through MSGR-6.9-IOS's `GroupMemberNames.firstName` ("Unknown" without a name). No aci crosses into
/// MsgrChatsFeature.
struct LiveChatListTyping: ChatListTypingObserving {
    let state: TypingState
    /// Whether the Typing indicators preference is on, read at every update.
    let typingIndicators: @Sendable () -> Bool
    /// The name this device knows for `aci` in `conversationID`, or nil.
    let memberName: @Sendable (_ conversationID: String, _ aci: String) -> String?

    func typingUpdates() -> AsyncStream<[String: ChatListTypers]> {
        let state = state
        let typingIndicators = typingIndicators
        let memberName = memberName
        let feed = TypingChangeFeed(state: state)
        // Consumer-driven (TypingChangeFeed): no task outlives the chat list's own iteration.
        return AsyncStream(unfolding: {
            guard await feed.next() else { return nil }
            let snapshot = await state.snapshot()
            return Self.typers(snapshot, indicatorsOn: typingIndicators(), memberName: memberName)
        })
    }

    /// What the chat list shows for `snapshot` (conversationId → typer acis in start order): nothing while the
    /// preference is off, else each conversation's typers as first names.
    static func typers(
        _ snapshot: [String: [String]],
        indicatorsOn: Bool,
        memberName: (_ conversationID: String, _ aci: String) -> String?
    ) -> [String: ChatListTypers] {
        guard indicatorsOn else { return [:] }
        var result: [String: ChatListTypers] = [:]
        for (conversationID, acis) in snapshot where !acis.isEmpty {
            result[conversationID] = ChatListTypers(
                firstNames: acis.map { GroupMemberNames.firstName(memberName(conversationID, $0)) }
            )
        }
        return result
    }
}

extension AppEnvironment {
    /// The Chats tab's typing seam over this process's `typing` state, the stored preference and the group roster's
    /// names (a direct row's copy needs no name).
    func makeChatListTyping() -> LiveChatListTyping {
        let preferences = preferences
        return LiveChatListTyping(
            state: typing,
            typingIndicators: { preferences.current().typingIndicators },
            memberName: typingMemberName()
        )
    }

    /// The name this device knows for a typer `aci` in group `conversationID` (nil for a direct one or no name): the
    /// one lookup both typing seams use.
    func typingMemberName() -> @Sendable (_ conversationID: String, _ aci: String) -> String? {
        let launchDatabase = database
        return { conversationID, aci in
            guard let database = try? launchDatabase.database() else { return nil }
            let groups = GroupStore(database: database)
            guard let group = try? groups.group(conversationID: conversationID) else { return nil }
            return try? groups.memberName(groupID: group.id, aci: aci)
        }
    }
}
