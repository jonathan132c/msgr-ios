/// The change-chat-background flow's copy (MSGR-29.2-IOS).
public extension ConversationPresenter {
    /// The overflow menu entry and the flow's title.
    static let changeChatBackgroundTitle = "Change chat background"
    /// Opens the system photo picker.
    static let chooseChatBackgroundTitle = "Choose photo"
    /// Restores the default background; offered only while a photo is set.
    static let removeChatBackgroundTitle = "Remove photo"
    /// Label for the decoded-photo marker in UI-test launches.
    static let chatBackgroundLabel = "Chat background"
    /// MSGR-11.202-IOS: the line under the header when the latest background change could not be applied.
    static let chatBackgroundFailedText = "Couldn't change the chat background. Try again."
    /// MSGR-29.3-IOS: the failure line's own button, which clears it.
    static let chatBackgroundFailedDismissTitle = "Dismiss"
    /// VoiceOver's name for that button, which reads apart from the line it closes.
    static let chatBackgroundFailedDismissLabel = "Dismiss the chat background failure"

    /// MSGR-11.202-IOS: the header's progress names the latest pending action, so a removal waiting behind an
    /// earlier photo write never reads as applying that photo.
    static func chatBackgroundProgressText(removing: Bool) -> String {
        removing ? "Removing chat background…" : "Applying chat background…"
    }

    /// What VoiceOver announces when `chatBackgroundFailed` goes from `previous` to `current`: the failure line once
    /// it appears, nothing when it clears (the MSGR-11.32-IOS pattern of `interactionFailedAnnouncement`).
    static func chatBackgroundFailedAnnouncement(previous: Bool, current: Bool) -> String? {
        current && !previous ? chatBackgroundFailedText : nil
    }
}
