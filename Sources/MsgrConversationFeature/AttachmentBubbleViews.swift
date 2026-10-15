import MsgrCore
import MsgrDesign
import SwiftUI
#if canImport(UIKit)
    import UIKit
#else
    import AppKit
#endif

/// One file inside a message bubble (MSGR-5.5-IOS), drawn from its `AttachmentRowContent`: a photo thumbnail, the voice
/// note row, a file row, or the "downloading" / "Couldn't open attachment" line. The view-once photo is drawn by
/// `ViewOnceBubble` instead of a bubble.
struct AttachmentContentView: View {
    let messageID: String
    let content: AttachmentRowContent
    let outgoing: Bool
    let model: ConversationModel

    var body: some View {
        switch content.kind {
        case .photo:
            AttachmentImageView(messageID: messageID, position: content.position, model: model)
                .accessibilityLabel(content.label)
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
            statusLine(content.label, systemName: "arrow.down.circle")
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
        .accessibilityIdentifier("attachment-photo")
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
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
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
