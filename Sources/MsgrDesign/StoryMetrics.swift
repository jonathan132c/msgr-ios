import Foundation

/// Stories.dc.html inline dimensions, shared by rendering and geometry assertions (MSGR-23.3-IOS).
public enum MsgrStoryMetric {
    public static let avatarSize: CGFloat = 56
    public static let ringRadius: CGFloat = 20
    public static let avatarInset: CGFloat = 5
    public static let avatarRadius: CGFloat = 15
    public static let newRingWidth: CGFloat = 2.5
    public static let viewedRingWidth: CGFloat = 2
    public static let ownRingWidth: CGFloat = 2
    public static let ownDash: CGFloat = 3
    public static let viewedOpacity: Double = 0.8
    public static let rowHeight: CGFloat = 72
    public static let rowGap: CGFloat = 14
    public static let textGap: CGFloat = 2
    public static let cardRadius: CGFloat = 18
    public static let cardInset: CGFloat = 12
    public static let cardHorizontalPadding: CGFloat = 8
    public static let cardVerticalPadding: CGFloat = 10
    public static let cardTop: CGFloat = 14
    public static let cardBottom: CGFloat = 6
    public static let badgeSize: CGFloat = 24
    public static let badgeRadius: CGFloat = 9
    public static let badgeBorder: CGFloat = 3
    public static let badgeOffset: CGFloat = 4
    public static let plusSize: CGFloat = 12
    public static let sectionTop: CGFloat = 14
    public static let sectionBottom: CGFloat = 6
    public static let sectionTracking: CGFloat = 0.6
    public static let footerTop: CGFloat = 12
    public static let footerGap: CGFloat = 8
    public static let footerIcon: CGFloat = 16
    public static let footerLineSpacing: CGFloat = 3
    /// MSGR-11.166-IOS: the largest point size the avatar tile's initials reach under Dynamic Type — the row-name
    /// size they are drawn at, since the 56 pt tile cannot grow with them.
    public static let initialsMaxSize: CGFloat = 16
}
