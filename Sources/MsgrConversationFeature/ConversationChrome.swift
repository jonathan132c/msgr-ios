import SwiftUI

/// How the conversation screen dresses itself (MSGR-32.12-IOS): as a full `.screen` of the compact layout (a Back
/// button in its header, 280 pt bubbles — exactly as before this ticket) or as the iPad split view's `.column` (the
/// artboard's 64 pt header with no Back, Video call, Voice call and Chat info, and 460 pt bubbles).
///
/// It is published in the environment (`EnvironmentValues.conversationChrome`), so the shell dresses the screen without
/// the conversation module knowing about the shell; the default is `.screen`, so a screen nobody dresses is the compact
/// one. `chatInfo` is the column's Chat info switch: true while the chat's info screen is shown. The header's Chat info
/// button toggles it; `ConversationChatInfoSync` opens the contact profile (or Group info) when it turns true, closes
/// it when it turns false, and writes false back when the user pops the info screen. A nil `chatInfo` leaves the Chat
/// info button to open the same destination directly.
public struct ConversationChrome {
    /// The two looks of the conversation screen.
    public enum Layout: Equatable, Sendable {
        /// The compact layout's full screen.
        case screen
        /// The regular layout's conversation column.
        case column
    }

    public var layout: Layout
    public var chatInfo: Binding<Bool>?

    public init(layout: Layout = .screen, chatInfo: Binding<Bool>? = nil) {
        self.layout = layout
        self.chatInfo = chatInfo
    }

    /// The compact layout's screen (the default).
    public static var screen: ConversationChrome {
        ConversationChrome()
    }

    /// The regular layout's column, with its Chat info switch.
    public static func column(chatInfo: Binding<Bool>?) -> ConversationChrome {
        ConversationChrome(layout: .column, chatInfo: chatInfo)
    }
}

public extension EnvironmentValues {
    /// The conversation screen's chrome (MSGR-32.12-IOS); `.screen` unless the regular shell sets `.column`.
    @Entry var conversationChrome: ConversationChrome = .screen
}
