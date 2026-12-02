import MsgrCore
import MsgrDesign
import SwiftUI

/// The share sheet's conversation picker (MSGR-28.4-IOS): a "Send to" header with Cancel, then one row per
/// conversation (`SharePickerModel`). Every visual value comes from `SharePickerStyle`; every row and button is at
/// least 44 pt tall, its whole 44 pt frame tappable. It lists conversation names, so it is registered as the sensitive
/// `.chatList` screen, protected while the stored Block screenshots preference (`SharePickerModel.blockScreenshots`)
/// is on. Identifiers: `share-picker`, `share-picker-cancel`, `share-picker-row-<id>`, `share-picker-unavailable`,
/// `share-picker-locked`, `share-picker-empty`, `share-picker-sending`, `share-picker-failed`, `share-picker-done`.
public struct SharePickerView: View {
    @Bindable private var model: SharePickerModel

    public init(model: SharePickerModel) {
        self.model = model
    }

    /// The header's title.
    static let title = "Send to"
    /// Shown when the app's store cannot be opened from the extension.
    static let unavailableText = "Open msgr to finish setting up, then share again."
    /// Shown while App lock is on: the list stays hidden until msgr itself is unlocked.
    static let lockedText = "App lock is on. Open msgr to share."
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
        .msgrSensitiveScreen(.chatList)
        .environment(\.msgrBlockScreenshots, model.blockScreenshots)
        .task { await model.load() }
    }

    private var header: some View {
        HStack {
            // Hidden (not removed) while a share is being written or has failed, so the title never moves.
            headerButton("Cancel") { model.cancel() }
                .opacity(model.showsCancel ? 1 : 0)
                .disabled(!model.showsCancel)
                .accessibilityHidden(!model.showsCancel)
                .accessibilityIdentifier("share-picker-cancel")
            Spacer()
            Text(Self.title)
                .font(MsgrFont.scaled(SharePickerStyle.titleFace, size: SharePickerStyle.titleSize))
                .foregroundStyle(SharePickerStyle.titleColor)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            // An invisible twin of Cancel, scaled with it, so the title is centred at every text size.
            headerButton("Cancel") {}
                .hidden()
                .accessibilityHidden(true)
        }
        .padding(.horizontal, SharePickerStyle.screenPadding)
        .frame(minHeight: SharePickerStyle.headerHeight)
    }

    /// A text button whose whole 44 pt frame takes taps (the frame and its content shape sit inside the label).
    private func headerButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(MsgrFont.scaled(SharePickerStyle.cancelFace, size: SharePickerStyle.cancelSize))
                .foregroundStyle(SharePickerStyle.cancelColor)
                .frame(minWidth: SharePickerStyle.cancelMinSize, minHeight: SharePickerStyle.cancelMinSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(MsgrPressStyle())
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
        case .locked:
            notice(Self.lockedText, identifier: "share-picker-locked")
        case .ready([]):
            notice(Self.emptyText, identifier: "share-picker-empty")
        case let .failed(text):
            VStack(spacing: SharePickerStyle.screenPadding) {
                notice(text, identifier: "share-picker-failed")
                headerButton(Self.doneText) { model.dismissFailure() }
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
            // The row's own rounded fill, grown 1 pt by the shared press style while held (MSGR-27.1-IOS).
            .msgrPressFill(
                SharePickerStyle.rowBackground,
                in: RoundedRectangle(cornerRadius: SharePickerStyle.rowCornerRadius)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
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
