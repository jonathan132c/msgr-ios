import MsgrDesign
import SwiftUI

/// Every visual value of the story viewer (design/msgr/StoryViewer.dc.html) through MsgrDesign tokens. The viewer is
/// always dark: a black stage and white chrome in both colour schemes.
enum StoryViewerStyle {
    typealias Metric = MsgrStoryViewerMetric

    static let stage = MsgrColor.storyStage
    static let chrome = MsgrColor.storyChrome
    static let replyBarGap = Metric.replyBarGap
    static let stageBottomRadius = Metric.stageBottomRadius
    static let tapZoneTop = Metric.tapZoneTop
    static let previousZoneFraction = Metric.previousZoneFraction

    static let barsTop = Metric.barsTop
    static let barHeight = Metric.barHeight
    static let barRadius = Metric.barRadius
    static let barGap = Metric.barGap
    static let barInset = Metric.barInset
    static let watched = MsgrColor.storyChrome.opacity(Metric.watchedOpacity)
    static let upcoming = MsgrColor.storyChrome.opacity(Metric.upcomingOpacity)
    static let fill = MsgrColor.storyChrome

    static let headerTop = Metric.headerTop
    static let headerHeight = Metric.headerHeight
    static let headerLeading = Metric.headerLeading
    static let headerTrailing = Metric.headerTrailing
    static let headerGap = Metric.headerGap
    static let avatarSize = Metric.avatarSize
    static let avatarRadius = Metric.avatarRadius
    static let buttonSize = Metric.buttonSize
    static let iconSize = Metric.iconSize
    static let closeIconSize = Metric.closeIconSize
    static let subtitleOpacity = Metric.subtitleOpacity

    static let textInset = Metric.textInset
    static let captionGap = Metric.captionGap
    static let captionOpacity = Metric.captionOpacity
    static let linkChipHeight = Metric.linkChipHeight
    static let linkChipPadding = Metric.linkChipPadding
    static let linkChipFill = MsgrColor.storyChrome.opacity(Metric.linkChipOpacity)
    static let displayTracking = Metric.displayTracking
    /// CSS `line-height: 1.12` at 34 pt, as the extra leading SwiftUI adds between lines.
    static let displayLineSpacing = Metric.displaySize * (Metric.displayLineHeight - 1)

    // MSGR-23.6-IOS: the reply bar.
    static let replyBarInset = Metric.replyBarInset
    static let replyBarBottom = Metric.replyBarBottom
    static let replyBarSpacing = Metric.replyBarSpacing
    static let replyFieldHeight = Metric.replyFieldHeight
    static let replyFieldRadius = Metric.replyFieldRadius
    static let replyFieldBorder = Metric.replyFieldBorder
    static let replyFieldStroke = MsgrColor.storyChrome.opacity(Metric.replyFieldBorderOpacity)
    static let replyFieldPadding = Metric.replyFieldPadding
    static let replyPlaceholder = MsgrColor.storyChrome.opacity(Metric.replyPlaceholderOpacity)
    static let reactButtonSize = Metric.reactButtonSize
    static let reactButtonRadius = Metric.reactButtonRadius
    static let reactButtonFill = MsgrColor.storyChrome.opacity(Metric.reactButtonOpacity)

    static var replyFont: Font {
        MsgrFont.scaled(MsgrFont.bodyRegular, size: Metric.replyTextSize, maximumSize: Metric.replyTextMaxSize)
    }

    static var reactEmojiFont: Font {
        .system(size: Metric.reactEmojiSize)
    }

    static var avatarFont: Font {
        MsgrFont.scaled(MsgrFont.bodySemiBold, size: Metric.avatarTextSize, maximumSize: Metric.avatarTextSize)
    }

    /// Capped so both header lines stay inside the fixed `headerHeight` at every Dynamic Type size (MSGR-11.173-IOS).
    static let nameMaxSize = Metric.nameMaxSize
    static let subtitleMaxSize = Metric.subtitleMaxSize

    static var nameFont: Font {
        MsgrFont.scaled(MsgrFont.bodySemiBold, size: Metric.nameSize, maximumSize: nameMaxSize)
    }

    static var subtitleFont: Font {
        MsgrFont.scaled(MsgrFont.bodyRegular, size: Metric.subtitleSize, maximumSize: subtitleMaxSize)
    }

    static var captionFont: Font {
        MsgrFont.scaled(MsgrFont.bodyRegular, size: Metric.captionSize)
    }

    /// The story font vocabulary (`StoryRules.fonts`): display = Bricolage bold, body = Hanken semibold, mono =
    /// JetBrains Mono medium, all at the artboard's 34 pt.
    static func storyFontName(_ font: String?) -> String {
        switch font {
        case "body": MsgrFont.bodySemiBold
        case "mono": MsgrFont.monoMedium
        default: MsgrFont.displayBold
        }
    }

    /// A text story's body grows with Dynamic Type up to `displayMaxSize`; one still too long for the stage shrinks
    /// down to `displayMinimumScale` rather than being clipped (MSGR-11.173-IOS).
    static let displayMaxSize = Metric.displayMaxSize
    static let displayMinimumScale = Metric.displayMinimumScale

    static func storyFont(_ font: String?) -> Font {
        MsgrFont.scaled(storyFontName(font), size: Metric.displaySize, maximumSize: displayMaxSize)
    }

    /// A text story's background from its wire id; the black stage for anything unknown.
    static func background(_ id: String?) -> Color {
        id.flatMap { MsgrColor.storyBackgrounds[$0] } ?? stage
    }

    static func tint(_ index: Int) -> MsgrAvatarTint {
        StoriesStyle.tint(index)
    }
}
