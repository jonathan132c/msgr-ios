import CoreGraphics

/// Attachment metrics (design/msgr/Conversation.dc.html: the voice note and the view-once photo, MSGR-5.5-IOS).
/// Sizes only — every color stays in Tokens.swift.
public extension MsgrMetric {
    /// Side of a voice message's play button.
    static let voicePlayButtonSize: CGFloat = 44
    /// Corner radius of a voice message's play button.
    static let voicePlayButtonCornerRadius: CGFloat = 15
    /// Width of one waveform bar.
    static let waveformBarWidth: CGFloat = 3
    /// Gap between two waveform bars.
    static let waveformBarGap: CGFloat = 3
    /// Corner radius of a waveform bar.
    static let waveformBarCornerRadius: CGFloat = 2
    /// Height of the loudest waveform bar.
    static let waveformMaxHeight: CGFloat = 28
    /// Height of a silent waveform bar (still visible).
    static let waveformMinHeight: CGFloat = 3
    /// Gap between a voice message's play button, waveform and chip.
    static let voiceRowGap: CGFloat = 10
    /// The voice chip's text ("0:42 · 1x").
    static let voiceChipSize: CGFloat = 13
    /// Height of a view-once photo bubble.
    static let viewOnceBubbleHeight: CGFloat = 48
    /// Width of a view-once bubble's dashed border.
    static let viewOnceBorderWidth: CGFloat = 1.5
    /// The tallest a photo thumbnail draws inside a bubble.
    static let attachmentImageMaxHeight: CGFloat = 240
    /// Side of a file attachment's document glyph.
    static let fileIconSize: CGFloat = 28
}
