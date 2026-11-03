import CoreGraphics

/// The conversation's typing row metrics (MSGR-4.17-IOS, design/msgr/Conversation.dc.html `.typing-dot` and the row's
/// `role="status"` line). Kept beside Tokens.swift only for that file's length limit; it spells no colour.
public extension MsgrMetric {
    /// Side of each of the typing row's three dots (`.typing-dot` `width: 4px; height: 4px`).
    static let typingDotSize: CGFloat = 4
    /// Gap between the typing row's dots, and between its text and the dot cluster (the row's `gap: 3px`).
    static let typingDotGap: CGFloat = 3
    /// Extra leading inset of the dot cluster after the text (the cluster's `padding-left: 1px`).
    static let typingDotLeadingInset: CGFloat = 1
    /// How far a typing dot rises at the peak of its bounce (`@keyframes typing-bounce` 30%: `translateY(-4px)`).
    static let typingDotRise: CGFloat = 4
}
