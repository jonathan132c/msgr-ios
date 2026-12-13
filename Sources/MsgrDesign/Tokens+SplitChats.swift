import SwiftUI

/// The Chats split view's geometry (MSGR-32.12-IOS, design/msgr/iPadMain.dc.html, the "Chats split view" artboard,
/// 1180 × 820): every value below is that artboard's inline style. Colours reuse the existing tokens (`surface`,
/// `raised`, `border` for `--line`, `muted`, `neutralFade`, `accentFade`, `onAccent`), so no new hex is spelled here.
/// Roles live in the features' `ChatListColumnStyle`, `ConversationStyle+Column` and the shell's
/// `SidebarStyle+Folders`.
public extension MsgrMetric {
    // MARK: Chat list column

    /// The column's header row (`height: 56px; padding: 0 16px 0 12px; gap: 8px`).
    static let splitChatsHeaderHeight: CGFloat = 56
    static let splitChatsHeaderLeading: CGFloat = 12
    static let splitChatsHeaderTrailing: CGFloat = 16
    static let splitChatsHeaderGap: CGFloat = 8
    /// The title (`font-size: 28px; letter-spacing: -0.5px`, Bricolage Grotesque bold).
    static let splitChatsTitleSize: CGFloat = 28
    static let splitChatsTitleTracking: CGFloat = -0.5
    /// The New message button (44 pt, radius 15, a 22 pt icon on the accent fade).
    static let splitChatsNewMessageSize: CGFloat = 44
    static let splitChatsNewMessageRadius: CGFloat = 15
    static let splitChatsNewMessageIconSize: CGFloat = 22
    /// The search field: outer padding `6px 16px 10px 16px`, a 44 pt field of radius 14, inner padding 14, gap 10,
    /// a 20 pt icon.
    static let splitChatsSearchTop: CGFloat = 6
    static let splitChatsSearchHorizontal: CGFloat = 16
    static let splitChatsSearchBottom: CGFloat = 10
    static let splitChatsSearchHeight: CGFloat = 44
    static let splitChatsSearchRadius: CGFloat = 14
    static let splitChatsSearchPadding: CGFloat = 14
    static let splitChatsSearchGap: CGFloat = 10
    static let splitChatsSearchIconSize: CGFloat = 20
    /// The list pane (`padding: 0 8px 20px 8px; gap: 2px`) and the selected row's radius (18).
    static let splitChatsListHorizontal: CGFloat = 8
    static let splitChatsListBottom: CGFloat = 20
    static let splitChatsRowGap: CGFloat = 2
    static let splitChatsRowRadius: CGFloat = 18
    /// A chat row's side padding (`padding: 0 12px`).
    static let splitChatsRowPadding: CGFloat = 12
    /// The message-request banner (`min-height: 56px; margin-bottom: 4px; padding: 0 10px; radius 16`, a 40 pt icon
    /// tile of radius 13 holding a 20 pt icon, a 2 pt text gap, an 18 pt chevron).
    static let splitChatsRequestHeight: CGFloat = 56
    static let splitChatsRequestBottom: CGFloat = 4
    static let splitChatsRequestPadding: CGFloat = 10
    static let splitChatsRequestRadius: CGFloat = 16
    static let splitChatsRequestIconTile: CGFloat = 40
    static let splitChatsRequestIconRadius: CGFloat = 13
    static let splitChatsRequestIconSize: CGFloat = 20
    static let splitChatsRequestTextGap: CGFloat = 2
    static let splitChatsRequestChevron: CGFloat = 18

    // MARK: Sidebar Folders section

    /// The "Folders" header (`padding: 22px 12px 8px 12px`), the New folder row's top margin (4), its plus icon (18)
    /// and its dashed border (1).
    static let sidebarFoldersHeaderTop: CGFloat = 22
    static let sidebarFoldersHeaderHorizontal: CGFloat = 12
    static let sidebarFoldersHeaderBottom: CGFloat = 8
    static let sidebarNewFolderTop: CGFloat = 4
    static let sidebarNewFolderIconSize: CGFloat = 18
    static let sidebarNewFolderBorderWidth: CGFloat = 1

    // MARK: Conversation column

    /// The header (`height: 64px; padding: 0 16px 0 24px; gap: 12px; border-bottom: 1px solid var(--raised)`): a 44 pt
    /// avatar of radius 14, the name at 17 pt, 44 pt buttons of radius 15 holding 20 pt icons.
    static let splitConversationHeaderHeight: CGFloat = 64
    static let splitConversationHeaderLeading: CGFloat = 24
    static let splitConversationHeaderTrailing: CGFloat = 16
    static let splitConversationHeaderGap: CGFloat = 12
    static let splitConversationAvatarSize: CGFloat = 44
    static let splitConversationAvatarRadius: CGFloat = 14
    static let splitConversationNameSize: CGFloat = 17
    static let splitConversationButtonSize: CGFloat = 44
    static let splitConversationButtonRadius: CGFloat = 15
    static let splitConversationButtonIconSize: CGFloat = 20
    static let splitConversationBorderWidth: CGFloat = 1
    /// The message pane (`padding: 24px 40px 16px 40px`) and the bubbles' cap (`max-width: 460px`).
    static let splitConversationListTop: CGFloat = 24
    static let splitConversationListHorizontal: CGFloat = 40
    static let splitConversationListBottom: CGFloat = 16
    static let splitBubbleMaxWidth: CGFloat = 460

    // MARK: Hardware keyboard hints (MSGR-32.3-IOS)

    /// The search field's ⌘F chip (`font-size: 12px; padding: 2px 6px; border: 1px solid var(--line); radius 6`).
    static let splitChatsSearchHintSize: CGFloat = 12
    static let splitChatsSearchHintVertical: CGFloat = 2
    static let splitChatsSearchHintHorizontal: CGFloat = 6
    static let splitChatsSearchHintRadius: CGFloat = 6
    static let splitChatsSearchHintBorderWidth: CGFloat = 1
    /// The composer's "Return to send" hint (`font-size: 12px`, 10 pt after the field's text).
    static let splitComposerHintSize: CGFloat = 12
    static let splitComposerHintGap: CGFloat = 10
}
