import Foundation

/// design/msgr/StoryCompose.dc.html's inline values (the "New text story" artboard, MSGR-23.14-IOS; the Photo / Video
/// canvas of MSGR-23.9-IOS reuses its frame and tool fill), shared by
/// rendering and geometry assertions. Colours stay in Tokens.swift (`MsgrColor.storyBackgrounds`, `accent`, `surface`,
/// `surface2` for the artboard's `raised`, `border` for its `line`, `timerInactiveRing` for its `line-strong`).
public enum MsgrStoryComposerMetric {
    // MARK: Header

    /// The header row (`height: 48px; padding: 0 8px`) and its Cancel button (`44px`) with its glyph (`22px`).
    public static let headerHeight: CGFloat = 48
    public static let headerInset: CGFloat = 8
    public static let cancelSize: CGFloat = 44
    public static let cancelIconSize: CGFloat = 22
    /// The segmented control (`padding: 3px; border-radius: 14px; font-size: 14px; font-weight: 600`), its selected
    /// segment (`border-radius: 11px`) and a segment's padding (`padding: 8px 16px`).
    public static let segmentedPadding: CGFloat = 3
    public static let segmentedRadius: CGFloat = 14
    public static let segmentRadius: CGFloat = 11
    public static let segmentTextSize: CGFloat = 14
    public static let segmentVerticalPadding: CGFloat = 8
    public static let segmentHorizontalPadding: CGFloat = 16

    // MARK: Canvas

    /// The canvas (`margin: 14px 16px 0 16px; height: 440px; border-radius: 24px; padding: 28px`).
    public static let canvasTop: CGFloat = 14
    public static let canvasHeight: CGFloat = 440
    public static let canvasSideMargin: CGFloat = 16
    public static let canvasRadius: CGFloat = 24
    public static let canvasPadding: CGFloat = 28
    /// The canvas text (Bricolage 700, `font-size: 32px; line-height: 1.15`).
    public static let bodySize: CGFloat = 32
    public static let bodyLineHeight: CGFloat = 1.15
    /// The "Type something" placeholder: the canvas text at reduced opacity.
    public static let placeholderOpacity: Double = 0.6
    /// The canvas tools (`top: 12px; right: 12px; gap: 6px`), each `40px`, `border-radius: 13px` on
    /// `rgba(0,0,0,.28)`; the Aa glyph is `font-size: 17px` and the link glyph `18px`.
    public static let toolInset: CGFloat = 12
    public static let toolGap: CGFloat = 6
    public static let toolSize: CGFloat = 40
    public static let toolRadius: CGFloat = 13
    public static let toolOpacity: Double = 0.28
    public static let toolTextSize: CGFloat = 17
    public static let toolIconSize: CGFloat = 18
    /// The link chip under the text: a capsule on the tools' dim fill.
    public static let linkChipTop: CGFloat = 16
    public static let linkChipHeight: CGFloat = 32
    public static let linkChipPadding: CGFloat = 12
    public static let linkChipTextSize: CGFloat = 13

    // MARK: Photo / Video canvas (MSGR-23.9-IOS)

    /// The empty Photo / Video canvas's pick button glyph and label gap; the canvas keeps the Text canvas's frame.
    public static let pickIconSize: CGFloat = 32
    public static let pickGap: CGFloat = 10
    public static let pickTextSize: CGFloat = 15
    /// The caption field over the media: the canvas tools' dim fill, `radius 13` like the tools, 15 pt text.
    public static let captionInset: CGFloat = 12
    public static let captionPadding: CGFloat = 12
    public static let captionRadius: CGFloat = 13
    public static let captionTextSize: CGFloat = 15
    /// The "Videos can be up to 30 seconds" line under the pick button.
    public static let mediaErrorTextSize: CGFloat = 13

    // MARK: Background swatches

    /// The radio group (`gap: 12px; margin-top: 16px`) of `32px` swatches (`border-radius: 12px`); the selected one has
    /// a `3px` background gap and a `2px` accent ring (`box-shadow: 0 0 0 3px var(--bg), 0 0 0 5px var(--accent)`).
    public static let swatchesTop: CGFloat = 16
    public static let swatchGap: CGFloat = 12
    public static let swatchSize: CGFloat = 32
    public static let swatchRadius: CGFloat = 12
    public static let swatchRingGap: CGFloat = 3
    public static let swatchRingWidth: CGFloat = 2

    // MARK: Send to card

    /// The card (`margin: 18px 16px 0 16px; border-radius: 18px`), its header (`padding: 12px 16px 6px 16px;
    /// font-size: 13px; font-weight: 600; letter-spacing: .6px`) and rows (`min-height: 48px; padding: 0 16px;
    /// gap: 12px; border-top: 1px`).
    public static let cardTop: CGFloat = 18
    public static let cardRadius: CGFloat = 18
    public static let cardHeaderTop: CGFloat = 12
    public static let cardHeaderBottom: CGFloat = 6
    public static let cardHeaderSize: CGFloat = 13
    public static let cardHeaderTracking: CGFloat = 0.6
    public static let cardPadding: CGFloat = 16
    public static let rowMinHeight: CGFloat = 48
    public static let rowGap: CGFloat = 12
    public static let separator: CGFloat = 1
    /// A row's title (`font-weight: 600; font-size: 15px`) and subtitle (`font-size: 12px`).
    public static let rowTitleSize: CGFloat = 15
    public static let rowSubtitleSize: CGFloat = 12
    /// A row's radio (`20px`, `border-radius: 10px`, `border: 2px`) and its dot (`10px`).
    public static let radioSize: CGFloat = 20
    public static let radioBorder: CGFloat = 2
    public static let radioDot: CGFloat = 10

    // MARK: Footer

    /// The footer (`margin: auto 16px 34px 16px; gap: 12px`), its note (`font-size: 12px; line-height: 1.4`) and Post
    /// (`height: 48px; padding: 0 22px; border-radius: 16px; font-size: 16px; font-weight: 600; gap: 8px`, an `18px`
    /// arrow).
    /// `34px` is the artboard's home-indicator area: the footer is drawn that far above the screen's bottom edge.
    public static let footerBottom: CGFloat = 34
    public static let footerGap: CGFloat = 12
    public static let footerTextSize: CGFloat = 12
    public static let footerLineHeight: CGFloat = 1.4
    public static let postHeight: CGFloat = 48
    public static let postPadding: CGFloat = 22
    public static let postRadius: CGFloat = 16
    public static let postTextSize: CGFloat = 16
    public static let postGap: CGFloat = 8
    public static let postIconSize: CGFloat = 18
    /// A disabled Post keeps its shape at reduced opacity.
    public static let postDisabledOpacity: Double = 0.4
    /// The failure line above the footer.
    public static let errorTextSize: CGFloat = 13
}
