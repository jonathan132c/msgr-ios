import MsgrDesign
import SwiftUI

/// The inspector panel's shell (MSGR-32.5-IOS, design/msgr/iPadGroupInfo.dc.html's `aside`): 360 pt wide on `surface2`
/// with a 1 pt `raised` leading border, a 56 pt header — the title ("Group info" / "Contact info", 17 pt / 600) and the
/// 44 pt Close button ("Close group info" / "Close contact info") — over the body the host supplies (the group or
/// contact content, each drawn over the SAME models the pushed screens use).
///
/// Identifiers: `conversation-inspector` (the panel, with its measured frame for the tests),
/// `conversation-inspector-title` and `conversation-inspector-close`. Every value comes from
/// `ConversationInspectorStyle`.
struct ConversationInspectorView<Content: View>: View {
    let isGroup: Bool
    let onClose: () -> Void
    @ViewBuilder let content: () -> Content

    /// Not read: declared so the view re-renders on a Dynamic Type change (MsgrFont.scaled, Tokens.swift).
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(spacing: 0) {
            header
            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .frame(width: ConversationInspectorStyle.width)
        .frame(maxHeight: .infinity)
        .background(ConversationInspectorStyle.fill.ignoresSafeArea())
        .overlay(alignment: .leading) {
            ConversationInspectorStyle.border
                .frame(width: ConversationInspectorStyle.borderWidth)
                .ignoresSafeArea()
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(GroupInfoPresenter.inspectorTitle(isGroup: isGroup))
        .accessibilityIdentifier("conversation-inspector")
        .msgrTestFrame("conversation-inspector")
    }

    private var header: some View {
        HStack(spacing: 0) {
            Text(GroupInfoPresenter.inspectorTitle(isGroup: isGroup))
                .font(ConversationInspectorStyle.titleFont)
                .foregroundStyle(ConversationInspectorStyle.ink)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("conversation-inspector-title")
            Spacer(minLength: 0)
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .resizable()
                    .scaledToFit()
                    .frame(
                        width: ConversationInspectorStyle.closeIconSize,
                        height: ConversationInspectorStyle.closeIconSize
                    )
                    .foregroundStyle(ConversationInspectorStyle.ink)
                    .frame(width: ConversationInspectorStyle.closeSize, height: ConversationInspectorStyle.closeSize)
                    .msgrPressFill(in: ConversationInspectorStyle.closeShape, traceID: "conversation-inspector-close")
                    .contentShape(ConversationInspectorStyle.closeShape)
            }
            .buttonStyle(MsgrPressStyle(paintsLabel: false))
            .accessibilityLabel(GroupInfoPresenter.closeLabel(isGroup: isGroup))
            .accessibilityIdentifier("conversation-inspector-close")
            .msgrTestAction("conversation-inspector-close") { onClose() }
        }
        .padding(ConversationInspectorStyle.headerPadding)
        .frame(height: ConversationInspectorStyle.headerHeight)
    }
}
