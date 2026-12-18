import MsgrDesign
import SwiftUI

/// The 56 pt conversation header (design/msgr/Conversation.dc.html): Back to chats, the avatar (the peer's profile
/// picture, MSGR-2.15-IOS, else its initials), the name with
/// its Verified slot and the timer subtitle ("Disappears after 1 week"), then Disappearing messages (opens the Timer
/// screen, MSGR-5.3-IOS), Video call (MSGR-8.4-IOS) and Voice call (MSGR-8.3-IOS). The
/// avatar and name block is one button (at least 44 pt) that opens the contact profile (MSGR-18.2-IOS, which holds
/// Verify safety number) — Group info in a group; the verified seal is drawn ONLY while `content.isVerified`.
/// MSGR-5.7-IOS: when `onBlock` is set (an accepted, unblocked chat) a 44 pt More menu offers Block; MSGR-29.2-IOS:
/// when `onChangeBackground` is set it also offers Change chat background (and the menu shows for it alone in a group).
/// MSGR-27.21-IOS: the four action buttons form one group spaced `ConversationStyle.headerActionGap` (3 pt) apart; the
/// Back / profile block / group gaps keep `headerGap` (8 pt), and the 44 pt targets and 22 pt glyphs are unchanged.
struct ConversationHeader: View {
    let content: ConversationHeaderContent
    let onBack: () -> Void
    var onVerify: () -> Void = {}
    var onBlock: (() -> Void)?
    /// Disappearing messages; nil (the button disabled) while the chat is a pending request or blocked
    /// (MSGR-5.7-IOS: a timer change is a message to the peer).
    var onTimer: (() -> Void)? = {}
    /// Voice call (MSGR-8.3-IOS); nil (the button disabled) in a group, a pending request, a blocked chat or one whose
    /// safety number changed.
    var onVoiceCall: (() -> Void)?
    /// Video call (MSGR-8.4-IOS); nil (the button disabled) exactly where Voice call is.
    var onVideoCall: (() -> Void)?
    /// The More menu's local Change chat background action (MSGR-29.2-IOS).
    var onChangeBackground: (() -> Void)?

    /// Not read: declared so the view re-renders on a Dynamic Type change (MsgrFont.scaled, Tokens.swift).
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// MSGR-32.12-IOS: `.screen` (the default) draws the header below; `.column` the iPad column's.
    @Environment(\.conversationChrome) private var chrome
    @GestureState private var profilePressed = false

    var body: some View {
        switch chrome.layout {
        case .screen:
            screenHeader
        case .column:
            ConversationColumnHeader(
                content: content, onVerify: onVerify, onVoiceCall: onVoiceCall, onVideoCall: onVideoCall,
                chatInfo: chrome.chatInfo, inspectorShown: chrome.showsInspector
            )
        }
    }

    /// The compact screen's header, exactly as it was before the split view.
    private var screenHeader: some View {
        HStack(spacing: ConversationStyle.headerGap) {
            HeaderButton(
                systemName: "chevron.left",
                label: "Back to chats",
                identifier: "conversation-back",
                action: onBack
            )
            // Not a SwiftUI Button: a button would fold the title and the Verified mark into its own label, and both
            // stay separately addressable (VoiceOver, UI tests). The block is tappable over at least 44 pt, and the
            // title carries the same action for VoiceOver.
            HStack(spacing: ConversationStyle.headerGap) {
                avatar
                nameBlock
            }
            .frame(maxWidth: .infinity, minHeight: ConversationStyle.minHitTarget, alignment: .leading)
            .msgrTestFrame("conversation-profile-block")
            .contentShape(Rectangle())
            .msgrPressFill(isPressed: profilePressed)
            .onTapGesture(perform: onVerify)
            .simultaneousGesture(
                DragGesture(minimumDistance: 0)
                    .updating($profilePressed) { value, pressed, _ in
                        let tapSlop = ConversationStyle.iconSize / 2
                        pressed = abs(value.translation.width) < tapSlop && abs(value.translation.height) < tapSlop
                    }
            )
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(content.isGroup ? "conversation-group-info" : "conversation-contact-profile")
            // MSGR-27.21-IOS: the four action buttons sit `headerActionGap` (3 pt) apart, not the base `headerGap`.
            HStack(spacing: ConversationStyle.headerActionGap) {
                // Disappearing messages (MSGR-5.3-IOS): the Timer screen.
                HeaderButton(
                    systemName: "timer",
                    label: TimerPresenter.title,
                    identifier: "conversation-timer-button",
                    action: { onTimer?() }
                )
                .disabled(onTimer == nil)
                // MSGR-8.4-IOS: live exactly where Voice call is (nil disables it).
                HeaderButton(
                    systemName: "video",
                    label: "Video call",
                    identifier: "conversation-video-call",
                    action: { onVideoCall?() }
                )
                .disabled(onVideoCall == nil)
                // MSGR-8.3-IOS: live in an accepted, unblocked 1:1 chat only (nil disables it).
                HeaderButton(
                    systemName: "phone",
                    label: "Voice call",
                    identifier: "conversation-voice-call",
                    action: { onVoiceCall?() }
                )
                .disabled(onVoiceCall == nil)
                if onBlock != nil || onChangeBackground != nil {
                    MsgrPressMenu {
                        // MSGR-29.2-IOS: the change-chat-background flow, the same one a background long-press opens.
                        if let onChangeBackground {
                            Button(action: onChangeBackground) {
                                Label(ConversationPresenter.changeChatBackgroundTitle, systemImage: "photo")
                            }
                            .accessibilityIdentifier("conversation-menu-change-background")
                        }
                        if let onBlock {
                            Button(role: .destructive, action: onBlock) {
                                Label(ConversationPresenter.blockTitle, systemImage: "hand.raised")
                            }
                            .accessibilityIdentifier("conversation-menu-block")
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .resizable()
                            .scaledToFit()
                            .frame(width: ConversationStyle.iconSize, height: ConversationStyle.iconSize)
                            .msgrTestFrame("conversation-more-glyph")
                            .foregroundStyle(ConversationStyle.headerForeground)
                            .frame(width: ConversationStyle.minHitTarget, height: ConversationStyle.minHitTarget)
                            .msgrTestFrame("conversation-more")
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("More")
                    .accessibilityIdentifier("conversation-more")
                }
            }
        }
        .padding(.horizontal, ConversationStyle.headerInset)
        .frame(minHeight: ConversationStyle.headerHeight)
    }

    private var nameBlock: some View {
        VStack(alignment: .leading, spacing: ConversationStyle.titleLineGap) {
            HStack(spacing: ConversationStyle.titleGap) {
                Text(content.name)
                    .font(ConversationStyle.nameFont)
                    .foregroundStyle(ConversationStyle.headerForeground)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityHint(
                        content.isGroup ? GroupInfoPresenter.groupInfoTitle : ContactProfilePresenter
                            .openContactProfile
                    )
                    .accessibilityAction { onVerify() }
                    .accessibilityIdentifier("conversation-title")
                if content.isVerified {
                    MsgrVerifiedBadge.besideName(font: ConversationStyle.nameFont)
                        .accessibilityLabel("Verified")
                        .accessibilityIdentifier("conversation-verified")
                }
            }
            if !content.subtitle.isEmpty {
                HStack(spacing: ConversationStyle.subtitleIconGap) {
                    Image(systemName: "timer")
                        .resizable()
                        .scaledToFit()
                        .frame(
                            width: ConversationStyle.subtitleIconSize,
                            height: ConversationStyle.subtitleIconSize
                        )
                        .accessibilityHidden(true)
                    Text(content.subtitle)
                        .font(ConversationStyle.captionFont)
                        .lineLimit(1)
                }
                .foregroundStyle(ConversationStyle.subtitle)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("conversation-subtitle")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The peer's picture when it has one that decodes (MSGR-2.15-IOS), else the initials tile on the conversation's
    /// tint: `conversation-avatar-image` or `conversation-avatar-initials` (the same `MsgrAvatarView` as the chat row).
    private var avatar: some View {
        MsgrAvatarView(
            picture: content.peerAvatar,
            size: ConversationStyle.avatarSize,
            cornerRadius: ConversationStyle.avatarCornerRadius,
            identifierPrefix: "conversation",
            pictureLabel: content.pictureLabel,
            placeholderLabel: content.placeholderLabel,
            screenshotsAllowed: content.peerScreenshotsAllowed
        ) {
            initials
        }
    }

    private var initials: some View {
        let tint = ConversationStyle.tint(index: content.tintIndex)
        return Text(content.initials)
            .font(ConversationStyle.avatarFont)
            .lineLimit(1)
            .foregroundStyle(tint.foreground)
            .frame(width: ConversationStyle.avatarSize, height: ConversationStyle.avatarSize)
            .background(
                tint.background,
                in: RoundedRectangle(cornerRadius: ConversationStyle.avatarCornerRadius, style: .continuous)
            )
    }
}

/// A 44 pt borderless header button with a 22 pt glyph.
private struct HeaderButton: View {
    let systemName: String
    let label: String
    let identifier: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .resizable()
                .scaledToFit()
                .frame(width: ConversationStyle.iconSize, height: ConversationStyle.iconSize)
                .msgrTestFrame("\(identifier)-glyph")
                .foregroundStyle(ConversationStyle.headerForeground)
                .frame(width: ConversationStyle.minHitTarget, height: ConversationStyle.minHitTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(MsgrPressStyle(traceID: identifier))
        .msgrTestFrame(identifier)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }
}
