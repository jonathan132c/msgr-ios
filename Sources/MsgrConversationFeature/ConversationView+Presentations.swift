import SwiftUI

/// The conversation screen's attachment preview sheet and the two full-screen viewers' presentation bindings and
/// content (moved out of `ConversationView` unchanged for its type length limit, MSGR-32.5-IOS).
extension ConversationView {
    /// Swiping away cancels a pick or dismisses an in-flight send's preview.
    var previewingAttachment: Binding<Bool> {
        Binding(
            get: { model.attachmentPreviewDraft != nil && !model.isContentLocked },
            set: { presented in
                if !presented, model.attachmentPreviewDraft != nil {
                    model.cancelAttachment()
                }
            }
        )
    }

    /// The view-once viewer is up while a photo is shown; however it is dismissed, the photo is consumed.
    var viewingOnce: Binding<Bool> {
        Binding(
            get: { model.viewOnce != nil && !model.isContentLocked },
            set: { presented in
                if !presented {
                    model.closeViewOnce()
                }
            }
        )
    }

    @ViewBuilder
    var viewOnceViewer: some View {
        if let presentation = model.viewOnce {
            ViewOnceViewer(presentation: presentation, blockScreenshots: blockScreenshots) {
                model.closeViewOnce()
            }
        }
    }

    /// MSGR-5.9-IOS: the image viewer is up while a photo is presented; however it is dismissed, its bytes are
    /// dropped. A cover leaves the message list in place, so closing it returns to the same position.
    var viewingImage: Binding<Bool> {
        Binding(get: { model.imageViewer != nil && !model.isContentLocked }, set: {
            if !$0 {
                model.closeImageViewer()
            }
        })
    }

    @ViewBuilder
    var imageViewer: some View {
        if model.imageViewer != nil {
            ImageViewer(
                content: model.imageViewerContent,
                blockScreenshots: blockScreenshots,
                onRetry: { model.retryImage() },
                onClose: { model.closeImageViewer() }
            )
        }
    }
}
