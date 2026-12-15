import Foundation

/// The lock-feedback banner's copy (MSGR-33.16-IOS): drawn above the composer of a 1:1 chat while one of the peer's
/// devices reports it cannot read the chat. Pure strings, so the presenter tests pin exactly what it says.
public extension ConversationPresenter {
    static let screenshotLockFeedbackIdentifier = "conversation-screenshot-lock-feedback"
    static let composerIdentifier = "conversation-composer"

    /// "<Name> can't read this chat until they turn on Block screenshots." (ASCII apostrophe).
    static func screenshotLockFeedback(name: String) -> String {
        "\(name) can't read this chat until they turn on Block screenshots."
    }
}

public extension ConversationModel {
    /// Whether the banner is shown: the peer reports a lock in a 1:1 chat. It never replaces or disables the composer,
    /// and a group never shows it (a lock report is 1:1 only).
    var showsScreenshotLockFeedback: Bool {
        header.peerReportsScreenshotLock && !isGroup
    }
}
