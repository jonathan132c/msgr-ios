import MsgrDesign
import SwiftUI

extension ConversationStyle {
    // MARK: Screenshot lock card (MSGR-33.10-IOS)

    static let lockCardFill = MsgrColor.surface2
    static let lockCardCornerRadius = MsgrMetric.safetyNumberBannerCornerRadius
    static let lockCardPadding = MsgrMetric.safetyNumberBannerPadding
    static let lockCardMargin = MsgrMetric.screenPadding
    static let lockCardGap = MsgrMetric.messageSpacing
    static let lockGlyph = MsgrColor.accent
    static let lockGlyphSize = MsgrMetric.iconSize
    static let lockTitle = MsgrColor.text
    static let lockBody = MsgrColor.muted
    /// Turn on Block screenshots: the shared accent fade, at least 44 pt tall.
    static let lockButtonFill = MsgrColor.accentFade
    static let lockButtonText = MsgrColor.onAccent
    static let lockButtonHeight = MsgrMetric.minHitTarget
}

/// The conversation's content under its header (MSGR-33.10-IOS): the message list and the composer, or — while the
/// other side requires screenshot blocking and this device's Block screenshots is off — only the lock card. Neither the
/// messages nor the composer are instantiated while locked. The model is told the device's Block screenshots
/// (`deviceBlocksScreenshots`) and decides the lock itself (`isContentLocked`), so no viewer or sheet over them can be
/// presented and no read receipt is reported — not even from the first snapshot.
struct ConversationLockSwitch<Messages: View>: View {
    let model: ConversationModel
    let onCamera: (@MainActor () -> Void)?
    /// The device's Block screenshots (`msgrBlockScreenshots`, read by the caller).
    let blockScreenshots: Bool
    let messages: Messages

    private var isLocked: Bool {
        model.isScreenshotLocked(blockScreenshots: blockScreenshots)
    }

    var body: some View {
        Group {
            if isLocked {
                ConversationLockCard(name: model.header.name, isGroup: model.isGroup)
            } else {
                messages
                // MSGR-33.16-IOS: its own row between the list and the composer, never an overlay.
                if model.showsScreenshotLockFeedback {
                    ConversationLockFeedbackBanner(name: model.header.name)
                }
                ComposerView(model: model, onCamera: onCamera)
            }
        }
        .onChange(of: blockScreenshots, initial: true) { _, blocks in
            model.deviceBlocksScreenshots = blocks
        }
    }
}

/// What the conversation shows INSTEAD of its messages and composer while the other side requires screenshot blocking
/// and this device's Block screenshots is off (MSGR-33.10-IOS): a centred card with the title, the line saying whose
/// requirement it is, and "Turn on Block screenshots", which runs the shell's `msgrEnableBlockScreenshots` — the same
/// write as the Privacy row — so the chat unlocks at once. The header stays above it; no message text is instantiated.
struct ConversationLockCard: View {
    let name: String
    let isGroup: Bool
    @Environment(\.msgrEnableBlockScreenshots) private var enableBlockScreenshots

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: ConversationStyle.lockCardCornerRadius, style: .continuous)
    }

    var body: some View {
        VStack(spacing: ConversationStyle.lockCardGap) {
            Image(systemName: "lock.fill")
                .resizable()
                .scaledToFit()
                .frame(width: ConversationStyle.lockGlyphSize, height: ConversationStyle.lockGlyphSize)
                .foregroundStyle(ConversationStyle.lockGlyph)
                .accessibilityHidden(true)
            Text(ConversationPresenter.screenshotLockTitle)
                .font(ConversationStyle.nameFont)
                .foregroundStyle(ConversationStyle.lockTitle)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier(ConversationPresenter.screenshotLockTitleIdentifier)
            Text(ConversationPresenter.screenshotLockBody(name: name, isGroup: isGroup))
                .font(ConversationStyle.bodyFont)
                .foregroundStyle(ConversationStyle.lockBody)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button { enableBlockScreenshots() } label: {
                Text(ConversationPresenter.screenshotLockButton)
                    .font(ConversationStyle.systemActionFont)
                    .foregroundStyle(ConversationStyle.lockButtonText)
                    .frame(maxWidth: .infinity, minHeight: ConversationStyle.lockButtonHeight)
                    .msgrPressFill(MsgrAccentFill.fade(ConversationStyle.lockButtonFill), in: shape)
                    .contentShape(shape)
            }
            .buttonStyle(MsgrPressStyle(paintsLabel: false))
            .accessibilityIdentifier(ConversationPresenter.screenshotLockButtonIdentifier)
        }
        .padding(ConversationStyle.lockCardPadding)
        .frame(maxWidth: .infinity)
        .background(ConversationStyle.lockCardFill, in: shape)
        .padding(.horizontal, ConversationStyle.lockCardMargin)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(ConversationPresenter.screenshotLockIdentifier)
    }
}
