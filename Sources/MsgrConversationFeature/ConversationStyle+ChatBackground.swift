import MsgrDesign

/// The chat background's values (MSGR-29.2-IOS). The photo itself is user content, not a token; the screen around it
/// keeps `screenBackground`, the header / composer / bubble surfaces are unchanged, and the flow is the system
/// confirmation dialog (its rows are the system's, each at least 44 pt).
extension ConversationStyle {
    /// The long edge, in pixels, the stored background is decoded at: the size the shell downscales it to.
    static let chatBackgroundDecodePixels = 1600
    static let chatBackgroundCaptionRadius = MsgrMetric.chatBackgroundCaptionRadius
    static let chatBackgroundCaptionHorizontalInset = MsgrMetric.chatBackgroundCaptionHorizontalInset
    static let chatBackgroundCaptionVerticalInset = MsgrMetric.chatBackgroundCaptionVerticalInset
    /// How long a press on the background (outside any bubble) is held before the flow opens: the system's
    /// long-press duration, the same a bubble's context menu takes.
    static let chatBackgroundPressDuration = 0.5
    /// The drawn photo's identifier.
    static let chatBackgroundIdentifier = "conversation-background-image"
}
