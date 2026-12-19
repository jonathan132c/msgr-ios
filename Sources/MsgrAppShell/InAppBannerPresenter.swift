import Foundation
import MsgrConversationFeature
import MsgrDesign
import MsgrStorage
import SwiftUI

/// All banner strings, including accessibility and speech, derive from this already sanitized value.
struct InAppBannerPresentation: Equatable, Sendable {
    let conversationID: String
    let messageID: String
    let title: String
    let avatar: Data?
    let body: String
    let count: Int
    /// MSGR-11.277-IOS: the sender allows screenshots (a direct conversation's stored flag; never a group): the avatar
    /// draws the warning dot, and `openLabel` names it because the avatar is hidden inside the one Open button.
    let screenshotsAllowed: Bool
    /// MSGR-19.5-IOS: a reaction's banner (its body is the "<name> liked / disliked / loves / reacted to your message"
    /// copy, never a message count).
    var isReaction = false

    var openLabel: String {
        screenshotsAllowed ? "Open \(title), \(MsgrScreenshotWarningDot.label)" : "Open \(title)"
    }

    var announcement: String {
        "\(title). \(body)"
    }
}

enum InAppBannerPresenter {
    static func presentation(
        _ message: InAppBannerMessage, count: Int, previewsOn: Bool
    ) -> InAppBannerPresentation {
        if message.isReaction {
            // MSGR-19.5-IOS: the reaction copy names only the reactor (the title) and the kind of message, so it is
            // shown whatever "Show message text" says, exactly as the system notification shows it.
            return InAppBannerPresentation(
                conversationID: message.conversationID, messageID: message.messageID,
                title: ConversationPresenter.name(message.title), avatar: message.avatar,
                body: message.preview ?? "New message", count: 1,
                screenshotsAllowed: message.screenshotsAllowed && !message.isGroup, isReaction: true
            )
        }
        let text = previewsOn ? message.preview : nil
        let generic = count > 1 ? "\(count) new messages" : "New message"
        let body = text.map { count > 1 ? "\(generic) · \($0)" : $0 } ?? generic
        return InAppBannerPresentation(
            conversationID: message.conversationID, messageID: message.messageID,
            title: ConversationPresenter.name(message.title), avatar: message.avatar, body: body, count: count,
            screenshotsAllowed: message.screenshotsAllowed && !message.isGroup
        )
    }

    static func speech(_ presentation: InAppBannerPresentation) -> AttributedString {
        var speech = AttributedString(presentation.announcement)
        speech.accessibilitySpeechAnnouncementPriority = .low
        return speech
    }
}
