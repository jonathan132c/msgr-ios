import MsgrDesign
import SwiftUI

/// The animated GIF media component (MSGR-5.15-IOS): a stored `image/gif` row decoded from the local encrypted store
/// (`ConversationModel.gifRendering`) and played frame by frame, looping as the GIF says. Bytes that do not decode
/// draw the generic `FileAttachmentRow` instead. With Reduce Motion on, only the first frame is shown. The timeline
/// redraws no faster than the GIF's shortest frame and stops once a finite GIF's every play finished
/// (`GIFAnimation.playbackEnd`); a tap plays it again from the start — it never opens the still photo viewer. Under
/// Reduce Motion that replay changes nothing visible, so no replay hint is announced (MSGR-11.81-IOS,
/// `ConversationPresenter.gifHint(reduceMotion:)`). Every visual value comes from `ConversationStyle`.
struct AnimatedGIFView: View {
    let messageID: String
    let content: AttachmentRowContent
    let outgoing: Bool
    let model: ConversationModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var rendering: GIFRendering?
    @State private var started = Date()
    @State private var finished = false

    var body: some View {
        Group {
            switch rendering {
            case let .animated(animation):
                Button {
                    started = Date()
                } label: {
                    frames(animation)
                }
                .buttonStyle(MsgrPressStyle())
                .accessibilityLabel(content.label)
                .accessibilityHint(ConversationPresenter.gifHint(reduceMotion: reduceMotion))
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
        .task(id: started) {
            // Every (re)start plays again until the GIF's last play ends; a forever GIF never finishes.
            finished = false
            guard case let .animated(animation) = rendering, let end = animation.playbackEnd else { return }
            try? await Task.sleep(for: .seconds(end))
            if !Task.isCancelled {
                finished = true
            }
        }
    }

    private func frames(_ animation: GIFAnimation) -> some View {
        let paused = reduceMotion || finished || animation.frames.count < 2
        return TimelineView(.animation(minimumInterval: animation.shortestDelay / 2, paused: paused)) { context in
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
