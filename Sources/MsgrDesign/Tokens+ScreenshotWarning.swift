import CoreGraphics

/// The screenshot warning dot's geometry (MSGR-33.7-IOS). Sizes only: the fill is `MsgrColor.warn` and the ring
/// `MsgrColor.background`, named where the dot is drawn (`MsgrScreenshotWarningDot`), never spelled here.
public extension MsgrMetric {
    /// The dot's diameter as a share of the avatar's diameter (25 %).
    static let screenshotWarningRatio: CGFloat = 0.25
    /// The smallest the dot's diameter ever is, in points (a 24 pt avatar still gets an 8 pt dot).
    static let screenshotWarningMinDiameter: CGFloat = 8
    /// The width of the background-coloured ring drawn behind the dot, outside its edge, in points.
    static let screenshotWarningRing: CGFloat = 2

    /// The dot's diameter on an avatar of `avatarSize`: 25 % of it, at least `screenshotWarningMinDiameter`.
    static func screenshotWarningDiameter(avatarSize: CGFloat) -> CGFloat {
        max(screenshotWarningMinDiameter, screenshotWarningRatio * avatarSize)
    }
}
