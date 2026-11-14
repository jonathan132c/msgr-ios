import Foundation

/// Who is typing in one conversation (MSGR-22.4-IOS), as the process's ONE typing state holds it — MsgrProtocol's
/// `TypingState`, the same map the Chats tab reads and live delivery feeds: the typers' first names in start order and
/// their newest `started`. Data only; no aci crosses into this module.
public struct ConversationTyping: Equatable, Sendable {
    /// Each typer's first name ("Unknown" without one), in start order; never empty.
    public let firstNames: [String]
    /// The newest `started` among them.
    public let lastStartedAt: Date

    public init(firstNames: [String], lastStartedAt: Date) {
        self.firstNames = firstNames
        self.lastStartedAt = lastStartedAt
    }
}

/// The conversation screen's read of the shared typing state (MSGR-22.4-IOS), filled by the shell over the
/// `TypingState` the Chats tab reads. `typingUpdates` yields the conversation's typers at once and after every change
/// (nil while nobody types); the 15 s expiry, a `stopped` and a landed message are the state's, never re-derived here.
/// Without one (DEBUG fixtures, tests) the screen reads the stored `ConversationSnapshot.typingSince` as before.
public protocol ConversationTypingObserving: Sendable {
    func typingUpdates(conversationID: String) -> AsyncStream<ConversationTyping?>
}

public extension ConversationPresenter {
    /// The typing row's copy for a group (MSGR-22.4-IOS), the chat row's rule: "Ines is typing", "Ines and Jonas are
    /// typing", "3 people are typing"; nil without typers.
    static func groupTypingText(firstNames: [String]) -> String? {
        switch firstNames.count {
        case 0: nil
        case 1: "\(firstNames[0]) is typing"
        case 2: "\(firstNames[0]) and \(firstNames[1]) are typing"
        default: "\(firstNames.count) people are typing"
        }
    }
}
