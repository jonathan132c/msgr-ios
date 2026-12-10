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
            AttachmentImageView(messageID: messageID, position: content.position, model: model)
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
        case let .video(durationMs, expiresAt):
            VideoAttachmentView(
                messageID: messageID, position: content.position, durationMs: durationMs, expiresAt: expiresAt,
                access: model.attachmentAccess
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
                if model.isRetryableMediaDownload(messageID: messageID, position: content.position) {
                    if retrying || model.attachmentActivity.isFetchingPendingDownloads {
                        PhotoLoadingTile(
                            label: content.label == ConversationPresenter.videoText
                                ? ConversationPresenter.preparingVideoText : ConversationPresenter.imageLoadingText,
                            tint: ConversationStyle.accentTint
                        )
                        .accessibilityIdentifier("attachment-download-loading")
                    } else {
                        statusLine(content.label, systemName: "arrow.down.circle")
                        Button {
                            guard !retrying else { return }
                            retrying = true
                            Task {
                                defer { retrying = false }
                                await model.retryMediaDownload(messageID: messageID, position: content.position)
                            }
                        } label: {
                            Text(ConversationPresenter.retryTitle)
                                .frame(minHeight: ConversationStyle.minHitTarget)
                        }
                        .buttonStyle(MsgrPressStyle(raised: ConversationStyle.bubblePressFill(outgoing: outgoing)))
                        .foregroundStyle(ConversationStyle.accentTint)
                        .accessibilityIdentifier("attachment-download-retry")
                    }
                } else {
                    statusLine(content.label, systemName: "arrow.down.circle")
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

    private enum Thumbnail {
        case loading
        case loaded(Image)
        case unavailable
    }

    @State private var thumbnail = Thumbnail.loading

    var body: some View {
        Group {
            switch thumbnail {
            case .loading:
                PhotoLoadingTile(label: ConversationPresenter.imageLoadingText, tint: ConversationStyle.accentTint)
                    .accessibilityIdentifier("attachment-thumbnail-loading")
            case let .loaded(image):
                openButton { image.resizable().scaledToFit() }
            case .unavailable:
                openButton {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(ConversationStyle.noticeText)
                        .frame(minWidth: ConversationStyle.minHitTarget, minHeight: ConversationStyle.minHitTarget)
                }
            }
        }
        .frame(maxHeight: ConversationStyle.attachmentImageMaxHeight)
        .clipShape(RoundedRectangle(cornerRadius: ConversationStyle.quoteCornerRadius, style: .continuous))
        .task {
            guard case .loading = thumbnail else { return }
            let data = await model.imageData(messageID: messageID, position: position)
            guard !Task.isCancelled else { return }
            thumbnail = data.flatMap(Self.image(from:)).map(Thumbnail.loaded) ?? .unavailable
        }
    }

    private func openButton(@ViewBuilder label: () -> some View) -> some View {
        Button {
            model.openImage(messageID: messageID, position: position)
        } label: {
            label()
        }
        .buttonStyle(MsgrPressStyle())
        .accessibilityLabel(ConversationPresenter.photoText)
        .accessibilityHint(ConversationPresenter.openPhotoHint)
        .accessibilityIdentifier("attachment-photo")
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
