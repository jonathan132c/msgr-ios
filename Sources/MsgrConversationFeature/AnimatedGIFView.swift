import MsgrDesign
import SwiftUI

/// The animated GIF media component (MSGR-5.15-IOS): a stored `image/gif` row decoded from the local encrypted store
/// (`ConversationModel.gifRendering`) and played frame by frame, looping as the GIF says. Bytes that do not decode
/// draw the generic `FileAttachmentRow` instead. With Reduce Motion on, only the first frame is shown. A tap opens
/// the full-screen image viewer, like a photo. Every visual value comes from `ConversationStyle`.
struct AnimatedGIFView: View {
    let messageID: String
    let content: AttachmentRowContent
    let outgoing: Bool
    let model: ConversationModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var rendering: GIFRendering?
    @State private var started = Date()

    var body: some View {
        Group {
            switch rendering {
            case let .animated(animation):
                Button {
                    model.openImage(messageID: messageID, position: content.position)
                } label: {
                    frames(animation)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(content.label)
                .accessibilityHint(ConversationPresenter.openPhotoHint)
                .accessibilityIdentifier("attachment-gif")
            case let .fallback(file):
                if case let .file(name, size) = file.kind {
                    FileAttachmentRow(
                        messageID: messageID,
                        position: file.position,
                        name: name,
                        size: size,
                        outgoing: outgoing,
                        model: model
                    )
                }
            case nil:
                placeholder
            }
        }
        .task(id: messageID) {
            guard rendering == nil else { return }
            rendering = await model.gifRendering(messageID: messageID, position: content.position)
            started = Date()
        }
    }

    private func frames(_ animation: GIFAnimation) -> some View {
        TimelineView(.animation(paused: reduceMotion || animation.frames.count < 2)) { context in
            let index = reduceMotion ? 0 : animation.frameIndex(at: context.date.timeIntervalSince(started))
            Image(decorative: animation.frames[index].image, scale: 1)
                .resizable()
                .scaledToFit()
        }
        .frame(maxHeight: ConversationStyle.attachmentImageMaxHeight)
        .clipShape(RoundedRectangle(cornerRadius: ConversationStyle.quoteCornerRadius, style: .continuous))
    }

    private var placeholder: some View {
        Image(systemName: "photo")
            .resizable()
            .scaledToFit()
            .frame(width: ConversationStyle.fileIconSize, height: ConversationStyle.fileIconSize)
            .foregroundStyle(ConversationStyle.noticeText)
            .frame(minWidth: ConversationStyle.minHitTarget, minHeight: ConversationStyle.minHitTarget)
            .accessibilityLabel(content.label)
    }
}
