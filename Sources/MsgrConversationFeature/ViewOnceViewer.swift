import MsgrDesign
import SwiftUI

/// The full-screen view-once viewer (MSGR-5.5-IOS): the photo, shown once, hosted in MsgrDesign's `SecureContainer`
/// so a screenshot or recording shows black while Block screenshots is on (MSGR-4.8-IOS). The photo was consumed as it
/// opened (file deleted, row marked consumed; the bubble reads "View-once photo · opened"), so it shows only the
/// in-memory bytes; closing it (the Close button, or the cover being dismissed any other way) calls
/// `ConversationModel.closeViewOnce`, which drops them.
struct ViewOnceViewer: View {
    let presentation: ViewOncePresentation
    let blockScreenshots: Bool
    let onClose: () -> Void

    var body: some View {
        SecureContainer(enabled: blockScreenshots) {
            ZStack(alignment: .topTrailing) {
                ConversationStyle.viewerBackground
                    .ignoresSafeArea()
                if let image = AttachmentImageView.image(from: presentation.imageData) {
                    image
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityLabel(ConversationPresenter.viewOnceText)
                } else {
                    Text(ConversationPresenter.unavailableText)
                        .font(ConversationStyle.captionFont)
                        .foregroundStyle(ConversationStyle.noticeText)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .resizable()
                        .scaledToFit()
                        .frame(width: ConversationStyle.iconSize, height: ConversationStyle.iconSize)
                        .foregroundStyle(ConversationStyle.headerForeground)
                        .frame(width: ConversationStyle.minHitTarget, height: ConversationStyle.minHitTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(MsgrPressStyle())
                .accessibilityLabel("Close")
                .accessibilityIdentifier("view-once-close")
                .padding(ConversationStyle.composerHorizontalPadding)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("view-once-viewer")
        }
    }
}
