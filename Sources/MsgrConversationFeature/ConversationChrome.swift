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
/// info button to open the same destination directly. MSGR-32.5-IOS: `infoPlacement` says where the switch shows it —
/// pushed as that screen (`.push`) or as the iPad's inspector beside the conversation (`.inspector`).
public struct ConversationChrome {
    /// The two looks of the conversation screen.
    public enum Layout: Equatable, Sendable {
        /// The compact layout's full screen.
        case screen
        /// The regular layout's conversation column.
        case column
    }

    /// Where the Chat info switch shows the info (MSGR-32.5-IOS).
    public enum InfoPlacement: Equatable, Sendable {
        /// The existing contact profile / Group info screen, pushed onto the conversation's navigation stack.
        case push
        /// The iPad's inspector panel beside the conversation (`ConversationInspectorHost`), 360 pt wide.
        case inspector
    }

    public var layout: Layout
    public var chatInfo: Binding<Bool>?
    /// MSGR-32.5-IOS: `.push` (the default, MSGR-32.12-IOS's behaviour) or `.inspector`; the shell chooses it from the
    /// window's width alone.
    public var infoPlacement: InfoPlacement

    public init(layout: Layout = .screen, chatInfo: Binding<Bool>? = nil, infoPlacement: InfoPlacement = .push) {
        self.layout = layout
        self.chatInfo = chatInfo
        self.infoPlacement = infoPlacement
    }

    /// Whether the info is drawn as the inspector: the switch exists, is on, and the placement is `.inspector`.
    public var showsInspector: Bool {
        infoPlacement == .inspector && chatInfo?.wrappedValue == true
    }

    /// The compact layout's screen (the default).
    public static var screen: ConversationChrome {
        ConversationChrome()
    }

    /// The regular layout's column, with its Chat info switch.
    public static func column(chatInfo: Binding<Bool>?, infoPlacement: InfoPlacement = .push) -> ConversationChrome {
        ConversationChrome(layout: .column, chatInfo: chatInfo, infoPlacement: infoPlacement)
    }
}

public extension EnvironmentValues {
    /// The conversation screen's chrome (MSGR-32.12-IOS); `.screen` unless the regular shell sets `.column`.
    @Entry var conversationChrome: ConversationChrome = .screen
}
