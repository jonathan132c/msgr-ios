import MsgrDesign
import SwiftUI

/// The conversation column's header (MSGR-32.12-IOS, design/msgr/iPadMain.dc.html's `main > header`): no Back button
/// (the chat list sits beside the column), the 44 pt avatar, the name (17 pt, semibold, with the verified badge only
/// while `content.isVerified`) over the 13 pt muted subtitle — one tappable block, at least 44 pt, that opens the
/// contact profile or Group info like the compact header's — then Video call, Voice call and Chat info, each a 44 pt
/// button of radius 15 on the neutral fade.
///
/// Video and Voice call are live exactly where the compact header's are (`onVideoCall` / `onVoiceCall` nil disables
/// them, and a disabled button draws flat). Chat info toggles the chrome's `chatInfo` switch, which
/// `ConversationChatInfoSync` turns into the info screen in this column; with no switch it opens the same destination
/// directly. The artboard has no Disappearing messages button and no More menu, so neither is drawn: Disappearing
/// messages and Block stay reachable from the info screen, and Change chat background from a press held on the list.
/// MSGR-32.5-IOS: while the info inspector shows (`inspectorShown`) the header is the inspector artboard's — Voice call
/// is not drawn, and Chat info reads "Hide chat info", selected, on the accent fade.
/// Every value comes from `ConversationStyle`'s column members.
struct ConversationColumnHeader: View {
    let content: ConversationHeaderContent
    let onVerify: () -> Void
    var onVoiceCall: (() -> Void)?
    var onVideoCall: (() -> Void)?
    var chatInfo: Binding<Bool>?
    /// MSGR-32.5-IOS: the inspector is showing beside the conversation. As the inspector artboard's header, Voice call
    /// is not drawn then (it keeps Video call and Hide chat info) and Chat info reads "Hide chat info" on the accent
    /// fade, selected.
    var inspectorShown = false

    /// Not read: declared so the view re-renders on a Dynamic Type change (MsgrFont.scaled, Tokens.swift).
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @GestureState private var profilePressed = false

    var body: some View {
        HStack(spacing: ConversationStyle.columnHeaderGap) {
            // Not a SwiftUI Button, for the compact header's reason: the title and the Verified mark stay separately
            // addressable. The block is tappable over at least 44 pt, and the title carries the same action.
            HStack(spacing: ConversationStyle.columnHeaderGap) {
                avatar
                nameBlock
            }
            .frame(maxWidth: .infinity, minHeight: ConversationStyle.minHitTarget, alignment: .leading)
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
            ColumnHeaderButton(
                systemName: "video", label: "Video call", identifier: "conversation-video-call", action: onVideoCall
            )
            if !inspectorShown {
                ColumnHeaderButton(
                    systemName: "phone", label: "Voice call", identifier: "conversation-voice-call",
                    action: onVoiceCall
                )
            }
            ColumnHeaderButton(
                systemName: "info.circle",
                label: inspectorShown ? GroupInfoPresenter.hideChatInfo : "Chat info",
                identifier: "conversation-chat-info",
                action: toggleChatInfo,
                isSelected: inspectorShown
            )
        }
        // MSGR-17.12-IOS: what the header rendered (DEBUG only): Voice call is drawn exactly while this reads "false".
        .msgrTestValue("conversation-header-inspector-shown", "\(inspectorShown)")
        .padding(ConversationStyle.columnHeaderPadding)
        .frame(height: ConversationStyle.columnHeaderHeight)
        .overlay(alignment: .bottom) {
            ConversationStyle.columnBorder
                .frame(height: ConversationStyle.columnBorderWidth)
                .accessibilityHidden(true)
        }
    }

    /// Flips the column's Chat info switch; without one, opens the info destination directly.
    private func toggleChatInfo() {
        guard let chatInfo else {
            onVerify()
            return
        }
        chatInfo.wrappedValue.toggle()
    }

    private var nameBlock: some View {
        VStack(alignment: .leading, spacing: ConversationStyle.titleLineGap) {
            HStack(spacing: ConversationStyle.titleGap) {
                Text(content.name)
                    .font(ConversationStyle.columnNameFont)
                    .foregroundStyle(ConversationStyle.headerForeground)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityHint(
                        content.isGroup ? GroupInfoPresenter.groupInfoTitle : ContactProfilePresenter
                            .openContactProfile
                    )
                    .accessibilityAction { onVerify() }
                    .accessibilityIdentifier("conversation-title")
                    .msgrTestValue("conversation-title", content.name)
                    .msgrTestFrame("conversation-title")
                if content.isVerified {
                    MsgrVerifiedBadge.besideName(font: ConversationStyle.columnNameFont)
                        .accessibilityLabel("Verified")
                        .accessibilityIdentifier("conversation-verified")
                }
            }
            if !content.subtitle.isEmpty {
                Text(content.subtitle)
                    .font(ConversationStyle.captionFont)
                    .foregroundStyle(ConversationStyle.subtitle)
                    .lineLimit(1)
                    .accessibilityIdentifier("conversation-subtitle")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The peer's picture when it decodes (MSGR-2.15-IOS), else the initials tile on the conversation's tint: the same
    /// `MsgrAvatarView` and identifiers as the compact header, at the column's 44 pt / radius 14.
    private var avatar: some View {
        MsgrAvatarView(
            picture: content.peerAvatar,
            size: ConversationStyle.columnAvatarSize,
            cornerRadius: ConversationStyle.columnAvatarCornerRadius,
            identifierPrefix: "conversation",
            pictureLabel: content.pictureLabel,
            placeholderLabel: content.placeholderLabel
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
            .frame(width: ConversationStyle.columnAvatarSize, height: ConversationStyle.columnAvatarSize)
            .background(
                tint.background,
                in: RoundedRectangle(cornerRadius: ConversationStyle.columnAvatarCornerRadius, style: .continuous)
            )
    }
}

/// A 44 pt header button of radius 15 on the neutral fade with a 20 pt icon; `action` nil disables it (it then draws
/// flat). DEBUG: the same action is registered with `MsgrTestProbe` under its identifier.
private struct ColumnHeaderButton: View {
    let systemName: String
    let label: String
    let identifier: String
    let action: (() -> Void)?
    /// MSGR-32.5-IOS: a pressed toggle (Hide chat info) fills with the accent fade under `onAccent` ink.
    var isSelected = false

    private var fill: any ShapeStyle {
        if isSelected {
            return ConversationStyle.columnButtonActiveFill
        }
        return ConversationStyle.columnButtonFill
    }

    var body: some View {
        Button {
            action?()
        } label: {
            Image(systemName: systemName)
                .resizable()
                .scaledToFit()
                .frame(width: ConversationStyle.columnButtonIconSize, height: ConversationStyle.columnButtonIconSize)
                .foregroundStyle(
                    isSelected ? ConversationStyle.columnButtonActiveInk : ConversationStyle.headerForeground
                )
                .frame(width: ConversationStyle.columnButtonSize, height: ConversationStyle.columnButtonSize)
                .msgrPressFill(fill, in: ConversationStyle.columnButtonShape, traceID: identifier)
                .contentShape(ConversationStyle.columnButtonShape)
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .disabled(action == nil)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier(identifier)
        .msgrTestAction(identifier) { action?() }
    }
}
