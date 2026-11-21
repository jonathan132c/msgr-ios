import Foundation

/// design/msgr/StoryViewer.dc.html's inline values (MSGR-23.12-IOS), shared by rendering and geometry assertions.
/// Colours stay in Tokens.swift (`MsgrColor.storyStage`, `storyChrome`, `storyBackgrounds`).
public enum MsgrStoryViewerMetric {
    // MARK: Stage

    /// The stage stops this far above the bottom, leaving room for the reply bar (`inset: 0 0 96px 0`).
    public static let replyBarGap: CGFloat = 96
    /// The stage's bottom corners (`border-radius: 0 0 24px 24px`).
    public static let stageBottomRadius: CGFloat = 24
    /// Where the tap zones start below the header (`top: 120px`).
    public static let tapZoneTop: CGFloat = 120
    /// The share of the stage's width that goes back (`width: 33%`); the rest goes forward.
    public static let previousZoneFraction: CGFloat = 1.0 / 3.0

    // MARK: Progress

    /// The progress bars' top (`top: 54px`).
    public static let barsTop: CGFloat = 54
    /// Height of one bar (`height: 3px`).
    public static let barHeight: CGFloat = 3
    /// The bars' corner radius (`border-radius: 2px`).
    public static let barRadius: CGFloat = 2
    /// Gap between bars (`gap: 4px`).
    public static let barGap: CGFloat = 4
    /// The bars' side margins (`left: 12px; right: 12px`).
    public static let barInset: CGFloat = 12
    /// A watched bar (`rgba(255,255,255,.95)`).
    public static let watchedOpacity: Double = 0.95
    /// An upcoming bar and the current bar's track (`rgba(255,255,255,.3)`).
    public static let upcomingOpacity: Double = 0.3
    /// Reduced motion draws the current bar statically half filled (`transform: scaleX(.5)`).
    public static let reducedMotionFill: Double = 0.5
    /// A text or photo story's length (`animation: sv-fill 5s linear`), in milliseconds.
    public static let storyMilliseconds: Int64 = 5000

    // MARK: Header

    /// The header's top (`top: 68px`) and height (`height: 48px`).
    public static let headerTop: CGFloat = 68
    public static let headerHeight: CGFloat = 48
    /// The header's leading (`left: 12px`) and trailing (`right: 8px`) insets.
    public static let headerLeading: CGFloat = 12
    public static let headerTrailing: CGFloat = 8
    /// Gap between the header's avatar, text and buttons (`gap: 10px`).
    public static let headerGap: CGFloat = 10
    /// The author avatar (`36px`, `border-radius: 13px`) and its initials (`font-size: 14px`, weight 600).
    public static let avatarSize: CGFloat = 36
    public static let avatarRadius: CGFloat = 13
    public static let avatarTextSize: CGFloat = 14
    /// The name (`font-size: 15px`, weight 600).
    public static let nameSize: CGFloat = 15
    /// The subtitle `<age> · <i> of <n>` (`font-size: 12px; opacity: .75`).
    public static let subtitleSize: CGFloat = 12
    public static let subtitleOpacity: Double = 0.75
    /// The largest Dynamic Type sizes of the name and subtitle (MSGR-11.173-IOS, the `replyTextMaxSize` precedent):
    /// both lines at a 1.25 line height still fit the fixed 48 pt header, (20 + 16) × 1.25 = 45 pt.
    public static let nameMaxSize: CGFloat = 20
    public static let subtitleMaxSize: CGFloat = 16
    /// The header buttons (`44px`) and their glyphs (`20px`, Close `22px`).
    public static let buttonSize: CGFloat = 44
    public static let iconSize: CGFloat = 20
    public static let closeIconSize: CGFloat = 22

    // MARK: Content

    /// The text block's side insets (`left: 32px; right: 32px`).
    public static let textInset: CGFloat = 32
    /// A display-font text story (Bricolage 700, `font-size: 34px; line-height: 1.12; letter-spacing: -0.4px`).
    public static let displaySize: CGFloat = 34
    public static let displayLineHeight: CGFloat = 1.12
    public static let displayTracking: CGFloat = -0.4
    /// The largest Dynamic Type size of a text story's body (MSGR-11.173-IOS): it grows from 34 pt to at most 44 pt,
    /// and a body still too long for the stage shrinks to as little as half that size instead of being clipped.
    public static let displayMaxSize: CGFloat = 44
    public static let displayMinimumScale: CGFloat = 0.5
    /// The caption (`margin-top: 18px; font-size: 14px; opacity: .7`).
    public static let captionGap: CGFloat = 18
    public static let captionSize: CGFloat = 14
    public static let captionOpacity: Double = 0.7
    /// The link chip: a 44 pt capsule on the caption's scale.
    public static let linkChipHeight: CGFloat = 44
    public static let linkChipPadding: CGFloat = 16
    public static let linkChipOpacity: Double = 0.12

    // MARK: Reply bar (MSGR-23.6-IOS)

    /// The bar's side insets (`left: 12px; right: 12px`), its distance from the bottom (`bottom: 30px`) and the gap
    /// between the field and the buttons (`gap: 8px`).
    public static let replyBarInset: CGFloat = 12
    public static let replyBarBottom: CGFloat = 30
    public static let replyBarSpacing: CGFloat = 8
    /// The field (`height: 48px; border-radius: 24px; border: 1px solid rgba(255,255,255,.35); padding: 0 18px`).
    public static let replyFieldHeight: CGFloat = 48
    public static let replyFieldRadius: CGFloat = 24
    public static let replyFieldBorder: CGFloat = 1
    public static let replyFieldBorderOpacity: Double = 0.35
    public static let replyFieldPadding: CGFloat = 18
    /// The field's text and placeholder (`font-size: 15px; color: rgba(255,255,255,.7)`).
    public static let replyTextSize: CGFloat = 15
    /// The largest Dynamic Type size of that text: one line of it still fits inside the fixed 48 pt capsule.
    public static let replyTextMaxSize: CGFloat = 26
    public static let replyPlaceholderOpacity: Double = 0.7
    /// A React button (`width: 44px; height: 44px; border-radius: 22px; background: rgba(255,255,255,.12)`) and its
    /// emoji (`font-size: 20px`).
    public static let reactButtonSize: CGFloat = 44
    public static let reactButtonRadius: CGFloat = 22
    public static let reactButtonOpacity: Double = 0.12
    public static let reactEmojiSize: CGFloat = 20
}
