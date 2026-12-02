import MsgrCore
import MsgrDesign
import SwiftUI
#if canImport(UIKit)
    import UIKit
#else
    import AppKit
#endif

/// One file inside a message bubble (MSGR-5.5-IOS), drawn from its `AttachmentRowContent`: a photo thumbnail, an
/// animated GIF (MSGR-5.15-IOS), the voice note row, a file row, or the "downloading" / "Couldn't open attachment"
/// line. The view-once photo is drawn by
/// `ViewOnceBubble` instead of a bubble. A photo thumbnail opens the full-screen `ImageViewer` (MSGR-5.9-IOS).
struct AttachmentContentView: View {
    let messageID: String
    let content: AttachmentRowContent
    let outgoing: Bool
    let model: ConversationModel
    @State private var retrying = false

    var body: some View {
        switch content.kind {
        case .photo:
            // MSGR-5.9-IOS: a tap opens the photo in the full-screen image viewer (the model re-checks it is a
            // stored, non-view-once photo). A plain button, so the bubble's long-press menu and swipe still work.
            Button {
                model.openImage(messageID: messageID, position: content.position)
            } label: {
                AttachmentImageView(messageID: messageID, position: content.position, model: model)
            }
            .buttonStyle(MsgrPressStyle())
            .accessibilityLabel(content.label)
            .accessibilityHint(ConversationPresenter.openPhotoHint)
            .accessibilityIdentifier("attachment-photo")
        case .gif:
            // MSGR-5.15-IOS: the animated GIF component (it falls back to the file row on undecodable bytes).
            AnimatedGIFView(messageID: messageID, content: content, outgoing: outgoing, model: model)
        case let .voice(durationMs, _):
            VoiceMessageRow(
                messageID: messageID,
                position: content.position,
                durationMs: durationMs,
                outgoing: outgoing,
                label: content.label,
                model: model
            )
        case let .file(name, size):
            FileAttachmentRow(
                messageID: messageID,
                position: content.position,
                name: name,
                size: size,
                outgoing: outgoing,
                model: model
            )
        case .downloading:
            VStack {
                statusLine(content.label, systemName: "arrow.down.circle")
                if model.isRetryableImageDownload(messageID: messageID, position: content.position) {
                    if retrying {
                        ProgressView(ConversationPresenter.imageLoadingText)
                            .accessibilityIdentifier("attachment-download-loading")
                    } else {
                        Button {
                            guard !retrying else { return }
                            retrying = true
                            Task {
                                defer { retrying = false }
                                await model.retryImageDownload(messageID: messageID, position: content.position)
                            }
                        } label: {
                            Text(ConversationPresenter.retryTitle)
                                .frame(minHeight: ConversationStyle.minHitTarget)
                        }
                        .buttonStyle(MsgrPressStyle(raised: ConversationStyle.bubblePressFill(outgoing: outgoing)))
                        .foregroundStyle(ConversationStyle.accentTint)
                        .accessibilityIdentifier("attachment-download-retry")
                    }
                }
            }
            .accessibilityIdentifier("attachment-downloading")
        case .unavailable:
            statusLine(content.label, systemName: "exclamationmark.triangle")
                .accessibilityIdentifier("attachment-unavailable")
        case .viewOnce:
            // Drawn by ViewOnceBubble, never inside a bubble.
            EmptyView()
        }
    }

    private func statusLine(_ text: String, systemName: String) -> some View {
        Label(text, systemImage: systemName)
            .font(ConversationStyle.captionFont)
            .foregroundStyle(outgoing ? ConversationStyle.outgoingText : ConversationStyle.incomingTime)
            .frame(minHeight: ConversationStyle.minHitTarget)
            .accessibilityElement(children: .combine)
    }
}

/// A stored photo's decrypted thumbnail, loaded from the local store when it appears (never from the network).
struct AttachmentImageView: View {
    let messageID: String
    let position: Int
    let model: ConversationModel

    @State private var image: Image?

    var body: some View {
        Group {
            if let image {
                image
                    .resizable()
                    .scaledToFit()
            } else {
                Image(systemName: "photo")
                    .resizable()
                    .scaledToFit()
                    .frame(width: ConversationStyle.fileIconSize, height: ConversationStyle.fileIconSize)
                    .foregroundStyle(ConversationStyle.noticeText)
                    .frame(minWidth: ConversationStyle.minHitTarget, minHeight: ConversationStyle.minHitTarget)
            }
        }
        .frame(maxHeight: ConversationStyle.attachmentImageMaxHeight)
        .clipShape(RoundedRectangle(cornerRadius: ConversationStyle.quoteCornerRadius, style: .continuous))
        .task(id: messageID) {
            guard image == nil, let data = await model.imageData(messageID: messageID, position: position) else {
                return
            }
            image = Self.image(from: data)
        }
    }

    static func image(from data: Data) -> Image? {
        #if canImport(UIKit)
            UIImage(data: data).map(Image.init(uiImage:))
        #else
            NSImage(data: data).map(Image.init(nsImage:))
        #endif
    }
}

/// The view-once photo (design/msgr/Conversation.dc.html): a 48 pt bubble with a dashed `accent` border reading
/// "View-once photo" (tap to open full-screen once), "View-once photo · opened" after, "View-once photo · sent" on the
/// sender's side.
struct ViewOnceBubble: View {
    let messageID: String
    let content: AttachmentRowContent
    let outgoing: Bool
    let model: ConversationModel

    private var openable: Bool {
        content.kind == .viewOnce(openable: true)
    }

    var body: some View {
        HStack(spacing: 0) {
            if outgoing {
                Spacer(minLength: 0)
            }
            Button {
                model.openViewOnce(messageID: messageID)
            } label: {
                Label(content.label, systemImage: openable ? "1.circle" : "1.circle.fill")
                    .font(ConversationStyle.bodyFont)
                    .foregroundStyle(ConversationStyle.viewOnceText)
                    .padding(.horizontal, ConversationStyle.incomingHorizontalPadding)
                    .frame(minWidth: ConversationStyle.minHitTarget, minHeight: ConversationStyle.viewOnceHeight)
                    .msgrPressFill(in: RoundedRectangle(
                        cornerRadius: ConversationStyle.bubbleCornerRadius, style: .continuous
                    ))
                    .overlay {
                        RoundedRectangle(cornerRadius: ConversationStyle.bubbleCornerRadius, style: .continuous)
                            .strokeBorder(
                                ConversationStyle.viewOnceBorder,
                                style: StrokeStyle(
                                    lineWidth: ConversationStyle.viewOnceBorderWidth,
                                    dash: [ConversationStyle.viewOnceDash, ConversationStyle.viewOnceDash]
                                )
                            )
                    }
                    .chatBackgroundBubbleShape(Rectangle())
            }
            .buttonStyle(MsgrPressStyle(paintsLabel: false))
            .allowsHitTesting(openable)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(content.label)
            .accessibilityAddTraits(openable ? .isButton : .isStaticText)
            .accessibilityIdentifier("view-once-bubble")
            if !outgoing {
                Spacer(minLength: 0)
            }
        }
    }
}
