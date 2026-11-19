import Foundation
import MsgrConversationFeature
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

    var openLabel: String {
        "Open \(title)"
    }

    var announcement: String {
        "\(title). \(body)"
    }
}

enum InAppBannerPresenter {
    static func presentation(
        _ message: InAppBannerMessage, count: Int, previewsOn: Bool
    ) -> InAppBannerPresentation {
        let text = previewsOn ? message.preview : nil
        let generic = count > 1 ? "\(count) new messages" : "New message"
        let body = text.map { count > 1 ? "\(generic) · \($0)" : $0 } ?? generic
        return InAppBannerPresentation(
            conversationID: message.conversationID, messageID: message.messageID,
            title: ConversationPresenter.name(message.title), avatar: message.avatar, body: body, count: count
        )
    }

    static func speech(_ presentation: InAppBannerPresentation) -> AttributedString {
        var speech = AttributedString(presentation.announcement)
        speech.accessibilitySpeechAnnouncementPriority = .low
        return speech
    }
}
