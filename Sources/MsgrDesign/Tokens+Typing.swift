import CoreGraphics

/// The conversation's typing row metrics (MSGR-4.17-IOS, design/msgr/Conversation.dc.html `.typing-dot` and the row's
/// `role="status"` line) and the chat row's (MSGR-22.4-IOS). Kept beside Tokens.swift only for that file's length
/// limit; it spells no colour (both draw in existing `MsgrColor` roles).
public extension MsgrMetric {
    /// Side of each of the typing row's three dots (`.typing-dot` `width: 4px; height: 4px`).
    static let typingDotSize: CGFloat = 4
    /// Gap between the typing row's dots, and between its text and the dot cluster (the row's `gap: 3px`).
    static let typingDotGap: CGFloat = 3
    /// Extra leading inset of the dot cluster after the text (the cluster's `padding-left: 1px`).
    static let typingDotLeadingInset: CGFloat = 1
    /// How far a typing dot rises at the peak of its bounce (`@keyframes typing-bounce` 30%: `translateY(-4px)`).
    static let typingDotRise: CGFloat = 4

    // MARK: Chat-list typing (MSGR-22.4-IOS, design/msgr/ChatListTyping.dc.html)

    /// Side of each of a chat row's three typing dots (`.typing-dot` `width: 4px; height: 4px`).
    static let chatListTypingDotSize: CGFloat = 4
    /// The dots' corner radius (`border-radius: 2px`): circles.
    static let chatListTypingDotRadius: CGFloat = 2
    /// Gap between the dots, and between the typing text and the dots (`.row-typing` / the cluster's `gap: 3px`).
    static let chatListTypingDotGap: CGFloat = 3
    /// How far a dot rises at the peak of its bounce (`@keyframes typing-bounce` 30%: `translateY(-3px)`).
    static let chatListTypingDotRise: CGFloat = 3
    /// How far below its place the swapped-in line starts (`@keyframes swap-in` `translateY(3px)`).
    static let chatListTypingSwapOffset: CGFloat = 3
}
