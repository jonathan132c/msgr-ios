import MsgrDesign
import MsgrStorage
import SwiftUI

// The inspector's reusable pieces (MSGR-32.5-IOS), each drawn only from `ConversationInspectorStyle`.

/// Registers a screen as the sensitive `.conversation` screen only when it is a screen of its own. The inspector's
/// body sits inside `ConversationView`'s own registration, so it must not nest a second secure container.
struct ConversationSensitiveWhen: ViewModifier {
    let isScreen: Bool

    func body(content: Content) -> some View {
        if isScreen {
            content.msgrSensitiveScreen(.conversation)
        } else {
            content
        }
    }
}

/// One 52 pt card row: a 20 pt icon, the title, the muted value, a divider inset 46 pt under it. With an `action` it is
/// a button (the timer screen, the link sheet); without one a plain element that still reads its title and value.
struct InspectorValueRow: View {
    let symbol: String
    let title: String
    let value: String
    let identifier: String
    let showsDivider: Bool
    var action: (() -> Void)?

    var body: some View {
        if let action {
            Button(action: action) { content }
                .buttonStyle(MsgrPressStyle())
                .accessibilityLabel(title)
                .accessibilityValue(value)
                .accessibilityIdentifier(identifier)
        } else {
            content
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(title)
                .accessibilityValue(value)
                .accessibilityIdentifier(identifier)
        }
    }

    private var content: some View {
        HStack(spacing: ConversationInspectorStyle.rowGap) {
            Image(systemName: symbol)
                .resizable()
                .scaledToFit()
                .frame(width: ConversationInspectorStyle.rowIconSize, height: ConversationInspectorStyle.rowIconSize)
                .foregroundStyle(ConversationInspectorStyle.ink)
            Text(title)
                .font(ConversationInspectorStyle.rowFont)
                .foregroundStyle(ConversationInspectorStyle.ink)
            Spacer(minLength: 0)
            Text(value)
                .font(ConversationInspectorStyle.rowFont)
                .foregroundStyle(ConversationInspectorStyle.mutedInk)
        }
        .padding(.horizontal, ConversationInspectorStyle.rowPadding)
        .frame(maxWidth: .infinity, minHeight: ConversationInspectorStyle.rowHeight)
        .overlay(alignment: .bottom) {
            if showsDivider {
                ConversationInspectorStyle.dividerFill
                    .frame(height: ConversationInspectorStyle.dividerHeight)
                    .padding(.leading, ConversationInspectorStyle.dividerInset)
            }
        }
        .contentShape(Rectangle())
    }
}

/// The Add members tile: a 36 pt square with a 1 pt dashed `line-strong` outline holding an 18 pt plus.
struct InspectorAddTile: View {
    var body: some View {
        Image(systemName: "plus")
            .resizable()
            .scaledToFit()
            .frame(width: ConversationInspectorStyle.addIconSize, height: ConversationInspectorStyle.addIconSize)
            .foregroundStyle(ConversationInspectorStyle.ink)
            .frame(
                width: ConversationInspectorStyle.memberAvatarSize, height: ConversationInspectorStyle.memberAvatarSize
            )
            .overlay(
                ConversationInspectorStyle.memberAvatarShape.strokeBorder(
                    ConversationInspectorStyle.addBorder,
                    style: StrokeStyle(
                        lineWidth: ConversationInspectorStyle.addBorderWidth,
                        dash: [ConversationInspectorStyle.addDash, ConversationInspectorStyle.addDash]
                    )
                )
            )
            .accessibilityHidden(true)
    }
}
