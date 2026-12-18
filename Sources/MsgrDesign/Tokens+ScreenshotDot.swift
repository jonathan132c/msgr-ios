import SwiftUI

/// The screenshot warning dot's geometry (MSGR-33.7-IOS): a filled circle 25 % of the avatar's diameter and at least
/// 8 pt, with a 2 pt ring behind it. No new colour: the fill is `MsgrColor.warn`, the ring `MsgrColor.background`.
public extension MsgrMetric {
    /// The dot's diameter as a share of the avatar's.
    static let screenshotDotRatio: CGFloat = 0.25
    /// The smallest dot, in points.
    static let screenshotDotMinDiameter: CGFloat = 8
    /// The ring's width outside the dot, in points.
    static let screenshotDotRing: CGFloat = 2

    /// The dot's diameter for an avatar `size` points across: 25 %, never under 8 pt.
    static func screenshotDotDiameter(avatar size: CGFloat) -> CGFloat {
        max(screenshotDotMinDiameter, screenshotDotRatio * size)
    }
}
