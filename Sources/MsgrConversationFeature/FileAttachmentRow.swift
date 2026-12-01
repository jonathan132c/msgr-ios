import MsgrDesign
import SwiftUI
#if os(iOS)
    import QuickLook
    import UIKit
#endif

/// A file attachment (MSGR-5.5-IOS): its icon, name and size. Tapping it decrypts the file to a protected temp file and
/// opens it in `QLPreviewController` (iOS); the temp file is deleted when the preview is dismissed.
struct FileAttachmentRow: View {
    let messageID: String
    let position: Int
    let name: String
    let size: String
    let outgoing: Bool
    let model: ConversationModel

    @State private var previewing: PreviewedFile?

    var body: some View {
        Button(action: open) {
            HStack(spacing: ConversationStyle.composerGap) {
                Image(systemName: "doc")
                    .resizable()
                    .scaledToFit()
                    .frame(width: ConversationStyle.fileIconSize, height: ConversationStyle.fileIconSize)
                VStack(alignment: .leading, spacing: ConversationStyle.quoteSpacing) {
                    Text(name)
                        .font(ConversationStyle.quoteAuthorFont)
                        .lineLimit(2)
                    Text(size)
                        .font(ConversationStyle.statusFont)
                }
            }
            .foregroundStyle(outgoing ? ConversationStyle.outgoingText : ConversationStyle.incomingText)
            .frame(minHeight: ConversationStyle.minHitTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(MsgrPressStyle(raised: ConversationStyle.bubblePressFill(outgoing: outgoing)))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(name), \(size)")
        .accessibilityIdentifier("attachment-file")
        #if os(iOS)
            .sheet(item: $previewing, onDismiss: closePreview) { file in
                QuickLookPreview(url: file.url)
                    .ignoresSafeArea()
            }
        #endif
    }

    private func open() {
        Task {
            guard let url = await model.openFile(messageID: messageID, position: position) else { return }
            previewing = PreviewedFile(url: url)
        }
    }

    private func closePreview() {
        if let previewing {
            model.closeFile(previewing.url)
        }
        previewing = nil
    }
}

/// The decrypted temp file a preview shows.
private struct PreviewedFile: Identifiable {
    let url: URL
    var id: URL {
        url
    }
}

#if os(iOS)
    /// `QLPreviewController` over one local file.
    private struct QuickLookPreview: UIViewControllerRepresentable {
        let url: URL

        func makeCoordinator() -> Source {
            Source(url: url)
        }

        func makeUIViewController(context: Context) -> QLPreviewController {
            let controller = QLPreviewController()
            controller.dataSource = context.coordinator
            return controller
        }

        func updateUIViewController(_: QLPreviewController, context _: Context) {}

        final class Source: NSObject, QLPreviewControllerDataSource {
            let url: URL

            init(url: URL) {
                self.url = url
            }

            func numberOfPreviewItems(in _: QLPreviewController) -> Int {
                1
            }

            func previewController(_: QLPreviewController, previewItemAt _: Int) -> any QLPreviewItem {
                url as NSURL
            }
        }
    }
#endif
