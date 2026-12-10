import MsgrDesign
import SwiftUI

/// The picked file before it is sent (MSGR-5.5-IOS): its name and size (a thumbnail for an image), the View once toggle
/// for images only, and Send / Cancel. Sending goes through `ConversationModel.sendAttachment`, which refuses a file
/// over the cap before anything is requested.
struct AttachmentPreviewSheet: View {
    @Bindable var model: ConversationModel
    let draft: AttachmentDraft
    @State private var sendPressed = false
    @State private var cancelPressed = false

    private var isSending: Bool {
        model.attachmentActivity.showsSendingPhoto
    }

    private var presenter: ConversationPresenter {
        ConversationPresenter(calendar: .autoupdatingCurrent, locale: .autoupdatingCurrent)
    }

    /// The picked photo, decoded for the preview; nil for any other file.
    private var previewImage: Image? {
        guard draft.isImage, case let .data(data) = draft.content else { return nil }
        return AttachmentImageView.image(from: data)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: ConversationStyle.composerGap * 2) {
            if let image = previewImage {
                image
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: ConversationStyle.attachmentImageMaxHeight)
                    .clipShape(RoundedRectangle(cornerRadius: ConversationStyle.quoteCornerRadius, style: .continuous))
                    .overlay {
                        if isSending {
                            PhotoProgress(label: ConversationPresenter.sendingPhotoText, tint: .white)
                                .frame(width: PhotoProgress.badgeSize, height: PhotoProgress.badgeSize)
                                .background(.black.opacity(0.65), in: Circle())
                        }
                    }
            } else if isSending {
                PhotoLoadingTile(label: ConversationPresenter.sendingPhotoText, tint: ConversationStyle.accentTint)
            }
            Text(ConversationPresenter
                .fileName(draft.fileName ?? (draft.isImage ? ConversationPresenter.photoText : nil)))
                .font(ConversationStyle.nameFont)
                .foregroundStyle(ConversationStyle.headerForeground)
            Text(presenter.fileSize(draft.byteCount))
                .font(ConversationStyle.captionFont)
                .foregroundStyle(ConversationStyle.noticeText)
            if isSending {
                Text(ConversationPresenter.sendingPhotoText)
                    .font(ConversationStyle.captionFont)
                    .foregroundStyle(ConversationStyle.headerForeground)
                    .accessibilityHidden(true)
            }
            if draft.isImage, !isSending {
                Toggle("View once", isOn: $model.attachmentViewOnce)
                    .font(ConversationStyle.bodyFont)
                    .foregroundStyle(ConversationStyle.headerForeground)
                    .toggleStyle(ConversationStyle.switchStyle)
                    .frame(minHeight: ConversationStyle.minHitTarget)
                    .accessibilityIdentifier("attachment-view-once-toggle")
            }
            HStack(spacing: ConversationStyle.composerGap) {
                // The fill is painted on the whole cell, as for Send, while only the label takes taps.
                Button(isSending ? "Back to chat" : "Cancel", action: model.cancelAttachment)
                    .font(ConversationStyle.bodyFont)
                    .foregroundStyle(ConversationStyle.headerForeground)
                    .buttonStyle(MsgrPressStyle(paintsLabel: false, onPressChange: { cancelPressed = $0 }))
                    .frame(maxWidth: .infinity, minHeight: ConversationStyle.minHitTarget)
                    .msgrPressFill(
                        in: RoundedRectangle(
                            cornerRadius: ConversationStyle.composerCornerRadius, style: .continuous
                        ),
                        isPressed: cancelPressed
                    )
                    .contentShape(Rectangle())
                    .accessibilityIdentifier("attachment-cancel")
                if !isSending {
                    Button("Send", action: model.sendAttachment)
                        .font(ConversationStyle.nameFont)
                        .foregroundStyle(ConversationStyle.sendForeground)
                        .buttonStyle(MsgrPressStyle(paintsLabel: false, onPressChange: { sendPressed = $0 }))
                        .frame(maxWidth: .infinity, minHeight: ConversationStyle.minHitTarget)
                        .msgrPressFill(
                            ConversationStyle.sendFill,
                            in: RoundedRectangle(
                                cornerRadius: ConversationStyle.composerCornerRadius, style: .continuous
                            ),
                            isPressed: sendPressed
                        )
                        .contentShape(Rectangle())
                        .accessibilityIdentifier("attachment-send")
                }
            }
        }
        .padding(ConversationStyle.composerHorizontalPadding * 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(ConversationStyle.screenBackground.ignoresSafeArea())
        .accessibilityIdentifier("attachment-preview")
    }
}
