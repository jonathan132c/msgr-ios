import MsgrCore
import MsgrDesign
import SwiftUI

/// The share sheet's conversation picker (MSGR-28.4-IOS): a "Send to" header with Cancel, then one row per
/// conversation (`SharePickerModel`). Every visual value comes from `SharePickerStyle`; every row and button is at
/// least 44 pt tall. Identifiers: `share-picker`, `share-picker-cancel`, `share-picker-row-<id>`,
/// `share-picker-unavailable`, `share-picker-empty`, `share-picker-sending`, `share-picker-failed`,
/// `share-picker-done`.
public struct SharePickerView: View {
    @Bindable private var model: SharePickerModel

    public init(model: SharePickerModel) {
        self.model = model
    }

    /// The header's title.
    static let title = "Send to"
    /// Shown when the app's store cannot be opened from the extension.
    static let unavailableText = "Open msgr to finish setting up, then share again."
    static let sendingText = "Adding to the chat…"
    /// Shown for a set-up account with no chats to share into.
    static let emptyText = "No chats yet. Start a chat in msgr, then share again."
    /// Dismisses a failed share's notice.
    static let doneText = "Done"

    public var body: some View {
        VStack(spacing: 0) {
            header
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(SharePickerStyle.background.ignoresSafeArea())
        .accessibilityIdentifier("share-picker")
        .task { await model.load() }
    }

    private var header: some View {
        HStack {
            Button("Cancel") { model.cancel() }
                .font(MsgrFont.scaled(SharePickerStyle.cancelFace, size: SharePickerStyle.cancelSize))
                .foregroundStyle(SharePickerStyle.cancelColor)
                .frame(minWidth: SharePickerStyle.cancelMinSize, minHeight: SharePickerStyle.cancelMinSize)
                .accessibilityIdentifier("share-picker-cancel")
            Spacer()
            Text(Self.title)
                .font(MsgrFont.scaled(SharePickerStyle.titleFace, size: SharePickerStyle.titleSize))
                .foregroundStyle(SharePickerStyle.titleColor)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            Color.clear.frame(width: SharePickerStyle.cancelMinSize, height: SharePickerStyle.cancelMinSize)
        }
        .padding(.horizontal, SharePickerStyle.screenPadding)
        .frame(minHeight: SharePickerStyle.headerHeight)
    }

    @ViewBuilder
    private var content: some View {
        switch model.state {
        case .loading:
            ProgressView()
        case .sending:
            notice(Self.sendingText, identifier: "share-picker-sending")
        case .unavailable:
            notice(Self.unavailableText, identifier: "share-picker-unavailable")
        case .ready([]):
            notice(Self.emptyText, identifier: "share-picker-empty")
        case let .failed(text):
            VStack(spacing: SharePickerStyle.screenPadding) {
                notice(text, identifier: "share-picker-failed")
                Button(Self.doneText) { model.dismissFailure() }
                    .font(MsgrFont.scaled(SharePickerStyle.cancelFace, size: SharePickerStyle.cancelSize))
                    .foregroundStyle(SharePickerStyle.cancelColor)
                    .frame(minWidth: SharePickerStyle.cancelMinSize, minHeight: SharePickerStyle.cancelMinSize)
                    .accessibilityIdentifier("share-picker-done")
            }
        case let .ready(rows):
            ScrollView {
                LazyVStack(spacing: SharePickerStyle.rowGap) {
                    ForEach(rows) { row in
                        SharePickerRowView(row: row) { model.choose(row.id) }
                    }
                }
                .padding(.horizontal, SharePickerStyle.screenPadding)
            }
        }
    }

    private func notice(_ text: String, identifier: String) -> some View {
        Text(text)
            .font(MsgrFont.scaled(SharePickerStyle.noticeFace, size: SharePickerStyle.noticeSize))
            .foregroundStyle(SharePickerStyle.noticeColor)
            .multilineTextAlignment(.center)
            .padding(SharePickerStyle.screenPadding)
            .accessibilityIdentifier(identifier)
    }
}

/// One conversation row: a monogram tile and the conversation's name, the whole row one button.
private struct SharePickerRowView: View {
    let row: SharePickerRow
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: SharePickerStyle.rowSpacing) {
                monogram
                Text(row.name)
                    .font(MsgrFont.scaled(SharePickerStyle.rowFace, size: SharePickerStyle.rowNameSize))
                    .foregroundStyle(SharePickerStyle.rowNameColor)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, SharePickerStyle.rowSpacing)
            .frame(minHeight: max(SharePickerStyle.rowHeight, SharePickerStyle.rowMinHeight))
            .background(SharePickerStyle.rowBackground)
            .clipShape(RoundedRectangle(cornerRadius: SharePickerStyle.rowCornerRadius))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("share-picker-row-\(row.id)")
        .accessibilityLabel(row.name)
    }

    private var monogram: some View {
        let tints = MsgrColor.avatarTints
        let tint = tints[AvatarMonogram.tintIndex(for: row.id, count: tints.count)]
        return Text(AvatarMonogram.initials(for: row.name))
            .font(MsgrFont.scaled(SharePickerStyle.avatarFace, size: SharePickerStyle.avatarTextSize))
            .foregroundStyle(tint.foreground)
            .frame(width: SharePickerStyle.avatarSize, height: SharePickerStyle.avatarSize)
            .background(tint.background)
            .clipShape(Circle())
            .accessibilityHidden(true)
    }
}
