import CoreGraphics

/// The Verify safety number screen's sizes (MSGR-2.7-IOS). Its colors stay in Tokens.swift with the rest of the
/// palette; these live beside it only to keep that file within the length limit.
public extension MsgrMetric {
    /// A safety-number digit group (JetBrains Mono 500, `MsgrFont.monoMedium`).
    static let safetyNumberDigitSize: CGFloat = 20
    /// Horizontal gap between two digit groups on one line.
    static let safetyNumberGroupGap: CGFloat = 16
    /// Vertical gap between two lines of digit groups.
    static let safetyNumberLineGap: CGFloat = 10
    /// Side of the safety-number QR code.
    static let safetyNumberQRSize: CGFloat = 200
    /// Corner radius of the tile the QR code and the digits sit on.
    static let safetyNumberTileCornerRadius: CGFloat = 20
    /// Padding inside that tile.
    static let safetyNumberTilePadding: CGFloat = 16
    /// Gap between the Verify screen's sections.
    static let safetyNumberSectionGap: CGFloat = 20
    /// Side of the camera viewfinder the QR scanner draws.
    static let scannerViewfinderSize: CGFloat = 260
    /// Minimum height of the banner that replaces the composer while a changed safety number blocks sending.
    static let sendBlockedBannerMinHeight: CGFloat = 64
    /// Corner radius of that banner and of the Verify screen's match / mismatch banner.
    static let safetyNumberBannerCornerRadius: CGFloat = 16
    /// Padding inside those banners.
    static let safetyNumberBannerPadding: CGFloat = 12
}
