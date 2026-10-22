import MsgrDesign
import SwiftUI

/// Link-preview cards (MSGR-5.13-IOS) have no artboard: they reuse the quoted-reply block's tokens — inside a bubble
/// the quote block's fills (`surface` on an incoming `surface2` bubble, `quoteOnAccent` on an outgoing `accent` one),
/// its radius and padding; the hostname in the time line's colour, the title in the quote author's face, the
/// description in the quote face; a leading thumbnail one hit target square. Every card and every button around it is
/// at least 44 pt. No literal color or size is spelled here.
extension ConversationStyle {
    static let linkPreviewIncomingFill = MsgrColor.surface
    static let linkPreviewOutgoingFill = MsgrColor.quoteOnAccent
    static let linkPreviewCornerRadius = MsgrMetric.quoteCornerRadius
    static let linkPreviewPadding = MsgrMetric.quoteHorizontalPadding
    static let linkPreviewSpacing = MsgrMetric.quoteSpacing
    static let linkPreviewMinHeight = MsgrMetric.minHitTarget
    static let linkPreviewThumbnailSize = MsgrMetric.minHitTarget
    static let linkPreviewHostIncoming = MsgrColor.muted
    static let linkPreviewHostOutgoing = MsgrColor.onAccentMuted
    /// The composer's Generate preview button: accent text on the quote bar's `surface` fill, 44 pt tall.
    static let linkPreviewActionText = MsgrColor.accent
    static let linkPreviewComposerFill = MsgrColor.surface
    /// The card's text lines: the title at most two lines, the description at most three.
    static let linkPreviewTitleLines = 2
    static let linkPreviewDescriptionLines = 3

    /// The colours of a card in an incoming or an outgoing bubble (or the composer, `outgoing: false`).
    struct LinkPreviewPalette {
        let fill: Color
        let host: Color
        let text: Color
    }

    static func linkPreviewPalette(outgoing: Bool) -> LinkPreviewPalette {
        outgoing
            ? LinkPreviewPalette(fill: linkPreviewOutgoingFill, host: linkPreviewHostOutgoing, text: outgoingText)
            : LinkPreviewPalette(fill: linkPreviewIncomingFill, host: linkPreviewHostIncoming, text: incomingText)
    }

    /// The card's hostname line (Hanken 400, 12 pt).
    static var linkPreviewHostFont: Font {
        statusFont
    }

    /// The card's title (Hanken 600, 13 pt).
    static var linkPreviewTitleFont: Font {
        quoteAuthorFont
    }

    /// The card's description (Hanken 400, 13 pt).
    static var linkPreviewDescriptionFont: Font {
        quoteFont
    }
}
