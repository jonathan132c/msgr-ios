import Foundation

/// Who is typing in one conversation, as the chat list needs it (MSGR-22.4-IOS): the typers' first names in start
/// order, resolved by the shell (MSGR-6.9-IOS's group-row rule, "Unknown" for a member without a name). Never an aci:
/// this module never receives one.
public struct ChatListTypers: Equatable, Sendable {
    public let firstNames: [String]

    public init(firstNames: [String]) {
        self.firstNames = firstNames
    }

    /// How many people are typing.
    public var count: Int {
        firstNames.count
    }
}

/// The data-only seam the Chats tab reads typing through (MSGR-22.4-IOS). The shell fills it from MsgrProtocol's ONE
/// `TypingState`, fed by the live `EnvelopeProcessor` (`LiveChatListTyping`); this module never imports MsgrProtocol.
public protocol ChatListTypingObserving: Sendable {
    /// The conversations with someone typing (a conversation with nobody typing is absent), now and after every change.
    /// The Typing indicators preference (MSGR-4.8-IOS) is already applied: while it is off every value is empty.
    func typingUpdates() -> AsyncStream<[String: ChatListTypers]>
}
