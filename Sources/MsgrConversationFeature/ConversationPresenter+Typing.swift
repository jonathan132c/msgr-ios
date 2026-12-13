public extension ConversationPresenter {
    /// What VoiceOver announces for the typing row (MSGR-4.17-IOS): its copy, only when the row APPEARS (`previous`
    /// nil, `current` set). VoiceOver does not read inserted text by itself; a refresh of a row already shown and its
    /// disappearance announce nothing.
    static func typingAnnouncement(previous: String?, current: String?) -> String? {
        previous == nil ? current : nil
    }
}
