import MsgrDesign
import SwiftUI

/// What a pending message request shows in the composer's place (MSGR-5.7-IOS): who wants to message, then Accept,
/// Block and Report (each at least 44 pt). Nothing about the chat is sent until Accept.
struct RequestPanelView: View {
    let name: String
    let onAccept: () -> Void
    let onBlock: () -> Void
    let onReport: () -> Void

    var body: some View {
        VStack(spacing: ConversationStyle.composerGap) {
            Text(ConversationPresenter.requestPrompt(name: name))
                .font(ConversationStyle.captionFont)
                .foregroundStyle(ConversationStyle.requestText)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("conversation-request-prompt")
            HStack(spacing: ConversationStyle.composerGap) {
                panelButton(
                    ConversationPresenter.blockTitle,
                    destructive: true,
                    identifier: "conversation-request-block",
                    action: onBlock
                )
                panelButton(
                    ConversationPresenter.reportTitle,
                    destructive: true,
                    identifier: "conversation-request-report",
                    action: onReport
                )
                Button(action: onAccept) {
                    Text(ConversationPresenter.acceptTitle)
                        .font(ConversationStyle.systemActionFont)
                        .foregroundStyle(ConversationStyle.sendForeground)
                        .frame(maxWidth: .infinity, minHeight: ConversationStyle.minHitTarget)
                        .msgrPressFill(ConversationStyle.sendFill, in: buttonShape)
                        .contentShape(Rectangle())
                }
                .buttonStyle(MsgrPressStyle(paintsLabel: false))
                .accessibilityIdentifier("conversation-request-accept")
            }
        }
        .padding(ConversationStyle.requestPadding)
        .background(
            ConversationStyle.requestFill,
            in: RoundedRectangle(cornerRadius: ConversationStyle.requestCornerRadius, style: .continuous)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("conversation-request-sheet")
    }

    private var buttonShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: ConversationStyle.composerCornerRadius, style: .continuous)
    }

    private func panelButton(
        _ title: String,
        destructive: Bool,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(ConversationStyle.systemActionFont)
                .foregroundStyle(destructive ? ConversationStyle.requestDestructive : ConversationStyle.requestText)
                .frame(maxWidth: .infinity, minHeight: ConversationStyle.minHitTarget)
                .msgrPressFill(
                    ConversationStyle.requestButtonFill,
                    in: RoundedRectangle(cornerRadius: ConversationStyle.composerCornerRadius, style: .continuous)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .accessibilityIdentifier(identifier)
    }
}

/// What a blocked peer shows in the composer's place (MSGR-5.7-IOS): "You blocked this person · Unblock".
struct BlockedLineView: View {
    let onUnblock: () -> Void

    var body: some View {
        HStack(spacing: ConversationStyle.systemIconGap) {
            Text(ConversationPresenter.blockedText)
                .font(ConversationStyle.captionFont)
                .foregroundStyle(ConversationStyle.requestMuted)
                .accessibilityIdentifier("conversation-blocked-text")
            Text("·")
                .font(ConversationStyle.captionFont)
                .foregroundStyle(ConversationStyle.requestMuted)
                .accessibilityHidden(true)
            Button(action: onUnblock) {
                Text(ConversationPresenter.unblockTitle)
                    .font(ConversationStyle.systemActionFont)
                    .foregroundStyle(ConversationStyle.systemActionText)
                    .frame(minWidth: ConversationStyle.minHitTarget, minHeight: ConversationStyle.minHitTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(MsgrPressStyle(raised: ConversationStyle.surface2PressFill))
            .accessibilityIdentifier("conversation-unblock")
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, ConversationStyle.requestPadding)
        .background(
            ConversationStyle.requestFill,
            in: RoundedRectangle(cornerRadius: ConversationStyle.requestCornerRadius, style: .continuous)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("conversation-blocked")
    }
}
