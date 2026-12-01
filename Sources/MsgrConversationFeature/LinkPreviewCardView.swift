import MsgrDesign
import SwiftUI

/// A link-preview card's face (MSGR-5.13-IOS): an optional leading thumbnail, then the hostname, the title and the
/// description, on the quote block's fill. Plain `Text(verbatim:)` only — the metadata is inert text, never markdown,
/// never a link of its own. Used under a bubble (`MessageLinkPreviewView`) and above the composer (the draft's card).
struct LinkPreviewCardView: View {
    let hostname: String
    let title: String?
    let description: String?
    let thumbnail: Image?
    let outgoing: Bool

    var body: some View {
        let palette = ConversationStyle.linkPreviewPalette(outgoing: outgoing)
        HStack(alignment: .top, spacing: ConversationStyle.linkPreviewPadding) {
            if let thumbnail {
                thumbnail
                    .resizable()
                    .scaledToFill()
                    .frame(
                        width: ConversationStyle.linkPreviewThumbnailSize,
                        height: ConversationStyle.linkPreviewThumbnailSize
                    )
                    .clipShape(
                        RoundedRectangle(cornerRadius: ConversationStyle.linkPreviewCornerRadius, style: .continuous)
                    )
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: ConversationStyle.linkPreviewSpacing) {
                Text(verbatim: hostname)
                    .font(ConversationStyle.linkPreviewHostFont)
                    .foregroundStyle(palette.host)
                    .lineLimit(1)
                if let title {
                    Text(verbatim: title)
                        .font(ConversationStyle.linkPreviewTitleFont)
                        .foregroundStyle(palette.text)
                        .lineLimit(ConversationStyle.linkPreviewTitleLines)
                }
                if let description {
                    Text(verbatim: description)
                        .font(ConversationStyle.linkPreviewDescriptionFont)
                        .foregroundStyle(palette.text)
                        .lineLimit(ConversationStyle.linkPreviewDescriptionLines)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(ConversationStyle.linkPreviewPadding)
        .frame(maxWidth: .infinity, minHeight: ConversationStyle.linkPreviewMinHeight, alignment: .leading)
        .msgrPressFill(
            palette.fill,
            in: RoundedRectangle(cornerRadius: ConversationStyle.linkPreviewCornerRadius, style: .continuous)
        )
    }
}

/// A sent or received card under a bubble's text (MSGR-5.13-IOS): drawn only from the PERSISTED preview of the
/// message (`ConversationRow.linkPreview`), its thumbnail decrypted from the local encrypted store once downloaded —
/// never fetched from the linked site. Only an explicit tap (or the "Open link" accessibility action) opens the
/// persisted url, through `MessageLinkOpening`, which re-checks it.
struct MessageLinkPreviewView: View {
    let messageID: String
    let card: LinkPreviewCardContent
    let outgoing: Bool
    let model: ConversationModel

    @State private var thumbnail: Image?

    var body: some View {
        Button {
            MessageLinkOpening.open(card.url)
        } label: {
            LinkPreviewCardView(
                hostname: card.hostname,
                title: card.title,
                description: card.description,
                thumbnail: thumbnail,
                outgoing: outgoing
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(card.label)
        .accessibilityAddTraits(.isLink)
        .accessibilityAction(named: ConversationPresenter.openLinkPreviewAction) {
            MessageLinkOpening.open(card.url)
        }
        .accessibilityIdentifier("message-link-preview-\(messageID)")
        .task(id: card.thumbnailPosition) {
            guard let position = card.thumbnailPosition,
                  let data = await model.imageData(messageID: messageID, position: position)
            else { return }
            thumbnail = AttachmentImageView.image(from: data)
        }
    }
}
