import MsgrDesign
import SwiftUI

/// Every visual value of the text-story composer (design/msgr/StoryCompose.dc.html, MSGR-23.14-IOS) through MsgrDesign
/// tokens: the one place to swap them for design-system values.
enum StoryComposerStyle {
    typealias Metric = MsgrStoryComposerMetric

    // MARK: Colours (the artboard's custom properties)

    static let background = MsgrColor.background
    static let surface = MsgrColor.surface
    /// The artboard's `raised`: the selected segment.
    static let raised = MsgrColor.surface2
    static let foreground = MsgrColor.text
    static let muted = MsgrColor.muted
    /// The flat accent: rings, the selected radio's ring and accent text; never a fill.
    static let accent = MsgrColor.accent
    /// MSGR-27.7-IOS: the Post button and a selected radio's dot are filled with the shared accent fade.
    static let accentFill = MsgrColor.accentFade
    static let onAccent = MsgrColor.onAccent
    static let warn = MsgrColor.warn
    /// The artboard's `line`: the Send to card's row separators.
    static let line = MsgrColor.border
    /// The artboard's `line-strong`: an unselected radio's ring.
    static let lineStrong = MsgrColor.timerInactiveRing
    /// The canvas text and caret (`color: #fff`).
    static let canvasText = MsgrColor.storyChrome
    /// The canvas tools' fill (`rgba(0,0,0,.28)`).
    static let toolFill = MsgrColor.storyStage.opacity(Metric.toolOpacity)

    /// The "Type something" placeholder.
    static let placeholder = MsgrColor.storyChrome.opacity(Metric.placeholderOpacity)

    /// A text story's background from its wire id (the same mapping the viewer draws).
    static func canvasFill(_ id: String) -> Color {
        StoryViewerStyle.background(id)
    }

    // MARK: Geometry

    /// One swatch's tap area: the 32 pt swatch plus the 12 pt gap, which is exactly the 44 pt minimum target, so the
    /// row keeps the artboard's spacing while every swatch is comfortably tappable.
    static let swatchHitSize = max(MsgrMetric.minHitTarget, Metric.swatchSize + Metric.swatchGap)
    /// Font style's and Add link's tap area (MSGR-11.174-IOS): the 40 pt tool keeps the artboard's size inside a
    /// frame that reaches the 44 pt minimum target.
    static let toolHitSize = max(MsgrMetric.minHitTarget, Metric.toolSize)
    /// The tools' inset from the canvas corner, less the hit frame's overhang, so the 40 pt visuals stay where the
    /// artboard puts them.
    static let toolHitInset = max(0, Metric.toolInset - (toolHitSize - Metric.toolSize) / 2)
    /// The gap between the two hit frames that keeps the visuals `toolGap` apart.
    static let toolHitGap = max(0, Metric.toolGap - (toolHitSize - Metric.toolSize))
    /// The selected swatch's ring: a 3 pt background gap, then the 2 pt accent ring, outside the swatch.
    static let swatchRingOutset = Metric.swatchRingGap + Metric.swatchRingWidth
    static let swatchRingRadius = Metric.swatchRadius + swatchRingOutset
    /// Nothing tappable is ever shorter than this (Cancel, the segmented control, the canvas tools, Post).
    static let minHitTarget = MsgrMetric.minHitTarget
    /// How far a segment's tap area reaches above and below the segmented pill (MSGR-23.9-IOS), so each of the three
    /// segments is at least `minHitTarget` tall while the pill keeps the artboard's size.
    static let segmentHitOutset = max(
        0,
        (minHitTarget - Metric.segmentTextSize - 2 * Metric.segmentVerticalPadding - 2 * Metric.segmentedPadding) / 2
    )

    // MARK: Fonts

    /// The canvas text in the story's font (`StoryViewerStyle.storyFontName`: display = Bricolage bold, body = Hanken
    /// semibold, mono = JetBrains Mono medium) at the artboard's 32 pt.
    static func canvasFont(_ font: String) -> Font {
        MsgrFont.scaled(StoryViewerStyle.storyFontName(font), size: Metric.bodySize, maximumSize: Metric.bodySize)
    }

    /// CSS `line-height: 1.15` at 32 pt, as the extra leading SwiftUI adds between lines.
    static let canvasLineSpacing = Metric.bodySize * (Metric.bodyLineHeight - 1)
    static let footerLineSpacing = Metric.footerTextSize * (Metric.footerLineHeight - 1)

    static var segmentFont: Font {
        MsgrFont.scaled(MsgrFont.bodySemiBold, size: Metric.segmentTextSize)
    }

    static var toolFont: Font {
        MsgrFont.scaled(MsgrFont.displayBold, size: Metric.toolTextSize, maximumSize: Metric.toolTextSize)
    }

    static var chipFont: Font {
        MsgrFont.scaled(MsgrFont.bodyMedium, size: Metric.linkChipTextSize)
    }

    static var cardHeaderFont: Font {
        MsgrFont.scaled(MsgrFont.bodySemiBold, size: Metric.cardHeaderSize)
    }

    static var rowTitleFont: Font {
        MsgrFont.scaled(MsgrFont.bodySemiBold, size: Metric.rowTitleSize)
    }

    static var rowSubtitleFont: Font {
        MsgrFont.scaled(MsgrFont.bodyRegular, size: Metric.rowSubtitleSize)
    }

    static var footerFont: Font {
        MsgrFont.scaled(MsgrFont.bodyRegular, size: Metric.footerTextSize)
    }

    static var postFont: Font {
        MsgrFont.scaled(MsgrFont.bodySemiBold, size: Metric.postTextSize)
    }

    static var errorFont: Font {
        MsgrFont.scaled(MsgrFont.bodyMedium, size: Metric.errorTextSize)
    }

    // MARK: Photo / Video (MSGR-23.9-IOS)

    /// The selected segment's text; the others are muted (the artboard's `color: var(--muted)`, no fill).
    static func segmentForeground(selected: Bool) -> Color {
        selected ? foreground : muted
    }

    /// The selected segment's fill (`raised`); the others have none.
    static func segmentFill(selected: Bool) -> Color {
        selected ? raised : .clear
    }

    /// The Photo / Video canvas behind the media (the viewer's stage, so a letterboxed photo reads like a story).
    static let mediaCanvasFill = MsgrColor.storyStage

    static var pickFont: Font {
        MsgrFont.scaled(MsgrFont.bodySemiBold, size: Metric.pickTextSize)
    }

    static var captionFont: Font {
        MsgrFont.scaled(MsgrFont.bodyMedium, size: Metric.captionTextSize)
    }

    static var mediaErrorFont: Font {
        MsgrFont.scaled(MsgrFont.bodyMedium, size: Metric.mediaErrorTextSize)
    }
}
