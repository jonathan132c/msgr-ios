import MsgrDesign
import SwiftUI

/// All Stories.dc.html styling flows through design tokens.
enum StoriesStyle {
    static let background = MsgrColor.background
    static let surface = MsgrColor.surface
    /// MSGR-27.12-IOS: the header icon buttons (New text story, New photo story) fill with the shared neutral fade,
    /// like the chat list's header buttons; a disabled one keeps the former flat `surface`.
    static let headerButtonFill = MsgrNeutralFill(disabled: MsgrColor.surface)
    /// MSGR-27.12-IOS: the tappable My story card fills with the shared neutral fade (flat `surface` while disabled).
    static let cardFill = MsgrNeutralFill(disabled: MsgrColor.surface)
    static let foreground = MsgrColor.text
    static let muted = MsgrColor.muted
    /// The flat accent: the New rings, the active ring, accent text and tints; never a fill.
    static let accent = MsgrColor.accent
    /// MSGR-27.7-IOS: the My story card's plus badge is filled with the shared accent fade.
    static let badgeFill = MsgrColor.accentFade
    static let onAccent = MsgrColor.onAccent
    /// The artboard's lineStrong ring is the palette's existing `#4A565B` inactive-ring token.
    static let lineStrong = MsgrColor.timerInactiveRing
    static let screenPadding = MsgrMetric.screenPadding
    static let headerHeight = MsgrMetric.headerHeight
    static let buttonSize = MsgrMetric.minHitTarget
    static let buttonRadius = MsgrMetric.headerButtonCornerRadius
    static let buttonGap = MsgrMetric.headerButtonSpacing
    static let iconSize = MsgrMetric.iconSize
    static let avatarSize = MsgrStoryMetric.avatarSize
    static let ringRadius = MsgrStoryMetric.ringRadius
    static let avatarInset = MsgrStoryMetric.avatarInset
    static let avatarRadius = MsgrStoryMetric.avatarRadius
    static let newRingWidth = MsgrStoryMetric.newRingWidth
    static let viewedRingWidth = MsgrStoryMetric.viewedRingWidth
    static let ownRingWidth = MsgrStoryMetric.ownRingWidth
    static let ownDash = MsgrStoryMetric.ownDash
    static let viewedOpacity = MsgrStoryMetric.viewedOpacity
    static let rowHeight = MsgrStoryMetric.rowHeight
    static let rowGap = MsgrStoryMetric.rowGap
    static let textGap = MsgrStoryMetric.textGap
    static let cardRadius = MsgrStoryMetric.cardRadius
    static let cardInset = MsgrStoryMetric.cardInset
    static let cardHorizontalPadding = MsgrStoryMetric.cardHorizontalPadding
    static let cardVerticalPadding = MsgrStoryMetric.cardVerticalPadding
    static let cardTop = MsgrStoryMetric.cardTop
    static let cardBottom = MsgrStoryMetric.cardBottom
    static let badgeSize = MsgrStoryMetric.badgeSize
    static let badgeRadius = MsgrStoryMetric.badgeRadius
    static let badgeBorder = MsgrStoryMetric.badgeBorder
    static let badgeOffset = MsgrStoryMetric.badgeOffset
    static let plusSize = MsgrStoryMetric.plusSize
    static let sectionTop = MsgrStoryMetric.sectionTop
    static let sectionBottom = MsgrStoryMetric.sectionBottom
    static let sectionTracking = MsgrStoryMetric.sectionTracking
    static let footerTop = MsgrStoryMetric.footerTop
    static let footerGap = MsgrStoryMetric.footerGap
    static let footerIcon = MsgrStoryMetric.footerIcon
    static let footerLineSpacing = MsgrStoryMetric.footerLineSpacing
    static let titleSize = MsgrMetric.titleSize
    static let nameSize = MsgrMetric.rowNameSize
    static let captionSize = MsgrMetric.captionSize
    static var nameFont: Font {
        MsgrFont.scaled(MsgrFont.bodySemiBold, size: nameSize)
    }

    static let initialsMaxSize = MsgrStoryMetric.initialsMaxSize
    /// The avatar tile's initials: the row-name face, capped at `initialsMaxSize` so they stay inside the fixed tile
    /// at every Dynamic Type size (MSGR-11.166-IOS). The row name itself keeps `nameFont` and scales freely.
    static var initialsFont: Font {
        MsgrFont.scaled(MsgrFont.bodySemiBold, size: nameSize, maximumSize: initialsMaxSize)
    }

    static var captionFont: Font {
        MsgrFont.scaled(MsgrFont.bodyRegular, size: captionSize)
    }

    static var sectionFont: Font {
        MsgrFont.scaled(MsgrFont.bodySemiBold, size: captionSize)
    }

    // MSGR-23.17-IOS: the My story card while an own story is active. The design artboard was not available, so
    // every value is an existing token: the ring is the New row's accent ring at its width, drawn as a circle around a
    // circular preview inset like the avatar tile; the preview is the story's own background with its text in the
    // viewer's chrome colour, or the photo thumbnail, or a video glyph.
    static let activeRing = MsgrColor.accent
    static let activeRingWidth = MsgrStoryMetric.newRingWidth
    static let previewInset = MsgrStoryMetric.avatarInset
    static let previewText = MsgrColor.storyChrome
    static let previewTextLines = 3
    static let previewTextPadding = MsgrStoryMetric.textGap * 3
    static let previewGlyphSize = MsgrStoryMetric.plusSize * 2
    static let previewMinimumScale = StoryViewerStyle.displayMinimumScale
    static var previewFont: Font {
        MsgrFont.scaled(MsgrFont.bodySemiBold, size: MsgrStoryMetric.plusSize, maximumSize: MsgrStoryMetric.plusSize)
    }

    /// A text story's background from its wire id; the viewer's stage colour for anything unknown or a media story.
    static func previewBackground(_ id: String?) -> Color {
        id.flatMap { MsgrColor.storyBackgrounds[$0] } ?? MsgrColor.storyStage
    }

    static func tint(_ index: Int) -> MsgrAvatarTint {
        let tints = MsgrColor.avatarTints
        return tints[max(0, index) % tints.count]
    }
}
