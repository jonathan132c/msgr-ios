import SwiftUI

/// Phone card values from design/msgr/InAppNotification.dc.html, left 390 pt pane.
public enum InAppBannerMetric {
    public static let sideInset: CGFloat = 10
    public static let top: CGFloat = 54
    public static let corner: CGFloat = 22
    public static let border: CGFloat = 1
    public static let shadowRadius: CGFloat = 34
    public static let shadowY: CGFloat = 14
    public static let avatar: CGFloat = 40
    public static let avatarCorner: CGFloat = 13
    public static let gap: CGFloat = 12
    public static let padding: CGFloat = 12
    public static let bottomPadding: CGFloat = 14
    public static let trailingPadding: CGFloat = 44
    public static let textGap: CGFloat = 2
    public static let titleGap: CGFloat = 8
    public static let titleSize: CGFloat = 15
    public static let timeSize: CGFloat = 12
    public static let bodySize: CGFloat = 14
    public static let bodyLineSpacing: CGFloat = 2
    public static let bodyLines = 2
    public static let closeArtwork: CGFloat = 36
    public static let closeGlyph: CGFloat = 14
    public static let closeInset: CGFloat = 2
    public static let handleWidth: CGFloat = 36
    public static let handleHeight: CGFloat = 4
    public static let handleCorner: CGFloat = 2
    public static let handleBottom: CGFloat = 5
    public static let timerHeight: CGFloat = 2
    // .banner-in: 320ms cubic-bezier(.2,.9,.3,1.2) in InAppNotification.dc.html.
    public static let entrySeconds: Double = 0.320
    public static let entryControlX1: Double = 0.2
    public static let entryControlY1: Double = 0.9
    public static let entryControlX2: Double = 0.3
    public static let entryControlY2: Double = 1.2
    public static let entryOffset: CGFloat = -120
    public static let swipeDistance: CGFloat = 20
    public static let frameInterval: TimeInterval = 1 / 60
}
