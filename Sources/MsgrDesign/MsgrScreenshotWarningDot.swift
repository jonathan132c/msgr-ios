import SwiftUI

/// The red warning dot on the avatar of a person whose phone allows screenshots (MSGR-33.7-IOS): a filled circle in
/// `MsgrColor.warn`, 25 % of the avatar's diameter (never under 8 pt), with a 2 pt ring in the background colour behind
/// it so it reads against any picture or tint. Its top-left corner is the avatar's top-left corner; the ring extends
/// `MsgrMetric.screenshotWarningRing` beyond it. It is ONE accessibility element — an image labelled
/// `MsgrScreenshotWarningDot.label`, identified `<prefix>-screenshot-warning` — takes no touches, and is drawn only
/// for a person whose stored flag opened to `true` (callers pass false for group avatars and Note to Self).
///
/// Every size comes from `MsgrMetric`; the two colours are existing tokens, so nothing here spells a hex.
public struct MsgrScreenshotWarningDot: View {
    /// What VoiceOver reads (and what UI tests find) for the dot.
    public nonisolated static let label = "Allows screenshots"

    /// The accessibility identifier of the dot for the tile named `prefix`.
    public nonisolated static func identifier(prefix: String) -> String {
        "\(prefix)-screenshot-warning"
    }

    private let diameter: CGFloat
    private let identifierPrefix: String

    /// A dot sized for an avatar `avatarSize` points across, identified for the tile named `identifierPrefix`.
    public init(avatarSize: CGFloat, identifierPrefix: String) {
        diameter = MsgrMetric.screenshotWarningDiameter(avatarSize: avatarSize)
        self.identifierPrefix = identifierPrefix
    }

    public var body: some View {
        // The accessibility element is the FILL circle: its frame is `diameter` square with its top-left on the tile's
        // top-left. The background ring is drawn behind it as decoration, overflowing the fill evenly, and is not part
        // of the element.
        Circle()
            .fill(MsgrColor.warn)
            .frame(width: diameter, height: diameter)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Self.label)
            .accessibilityAddTraits(.isImage)
            .accessibilityIdentifier(Self.identifier(prefix: identifierPrefix))
            .background {
                Circle()
                    .fill(MsgrColor.background)
                    .frame(
                        width: diameter + 2 * MsgrMetric.screenshotWarningRing,
                        height: diameter + 2 * MsgrMetric.screenshotWarningRing
                    )
            }
            .allowsHitTesting(false)
    }
}

public extension View {
    /// Draws the screenshot warning dot at this view's top-left corner when `shows` (a person whose flag opened to
    /// true); nothing at all otherwise, so a view without the flag keeps exactly its accessibility tree. Apply it
    /// AFTER any `.accessibilityHidden` on the tile: the dot must stay reachable when the tile itself is hidden from
    /// VoiceOver (the chat row reads the tile into its own label). `avatarSize` is the tile's side in points.
    func msgrScreenshotWarning(_ shows: Bool, avatarSize: CGFloat, identifierPrefix: String) -> some View {
        overlay(alignment: .topLeading) {
            if shows {
                MsgrScreenshotWarningDot(avatarSize: avatarSize, identifierPrefix: identifierPrefix)
            }
        }
    }
}
