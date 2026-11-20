import Foundation

/// The ONE group typing copy (MSGR-22.4-IOS, design/msgr/ChatListTyping.dc.html), shared by the chat-list row
/// (`ChatRowPresenter.typingText`) and the conversation screen (`ConversationPresenter.groupTypingText`), so the two
/// can never word, pluralise or count the same typers differently: "<First> is typing", "<First> and <Second> are
/// typing", then "N people are typing" from three; nil without typers.
public enum GroupTypingCopy {
    /// The copy for `firstNames` in start order; nil when it is empty.
    public static func text(firstNames: [String]) -> String? {
        switch firstNames.count {
        case 0: nil
        case 1: "\(firstNames[0]) is typing"
        case 2: "\(firstNames[0]) and \(firstNames[1]) are typing"
        default: "\(firstNames.count) people are typing"
        }
    }
}
