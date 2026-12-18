import SwiftUI

/// The warning dot on the avatar of a person whose phone allows screenshots (MSGR-33.7-IOS): a filled `MsgrColor.warn`
/// circle with a `MsgrColor.background` ring behind it. Its layout size is the warn circle alone; the ring is drawn
/// `MsgrMetric.screenshotDotRing` outside it, so placing the view's origin at the avatar's top-left corner puts the
/// dot's frame there and the ring just beyond. One element read as "Allows screenshots"; it takes no touches.
public struct MsgrScreenshotWarningDot: View {
    /// What VoiceOver reads and UI tests find. `nonisolated` so the nonisolated row presenters whose one VoiceOver
    /// element replaces the dot's can read the same constant into their own labels.
    public nonisolated static let label = "Allows screenshots"

    private let diameter: CGFloat
    private let identifier: String

    /// - Parameters:
    ///   - diameter: the warn circle's diameter (`MsgrMetric.screenshotDotDiameter(avatar:)`).
    ///   - identifier: the accessibility identifier of the warn circle's element.
    public init(diameter: CGFloat, identifier: String) {
        self.diameter = diameter
        self.identifier = identifier
    }

    public var body: some View {
        // The element is the warn circle alone, identified BEFORE the ring is attached: an element (or identifier)
        // that also held the ring reported the ring's bounds, `screenshotDotRing` outside the avatar's corner
        // (ScreenshotWarningDotUITests).
        Circle()
            .fill(MsgrColor.warn)
            .frame(width: diameter, height: diameter)
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isImage)
            .accessibilityLabel(Self.label)
            .accessibilityIdentifier(identifier)
            .background {
                Circle()
                    .fill(MsgrColor.background)
                    .frame(
                        width: diameter + 2 * MsgrMetric.screenshotDotRing,
                        height: diameter + 2 * MsgrMetric.screenshotDotRing
                    )
                    .accessibilityHidden(true)
            }
            .allowsHitTesting(false)
    }
}

public extension View {
    /// Draws the warning dot at this person avatar's top-left corner when `shows` (and nothing at all otherwise),
    /// for an avatar `avatarSize` points across. Unlike `msgrVerifiedAvatar` the dot is NOT hidden from
    /// accessibility, so apply it OUTSIDE any `.accessibilityHidden` on the tile. `identifier` names the element for
    /// UI tests, and its frame is recorded under the same name for hosted tests.
    func msgrScreenshotWarningDot(_ shows: Bool, avatarSize: CGFloat, identifier: String) -> some View {
        overlay(alignment: .topLeading) {
            if shows {
                MsgrScreenshotWarningDot(
                    diameter: MsgrMetric.screenshotDotDiameter(avatar: avatarSize),
                    identifier: identifier
                )
                .msgrTestFrame(identifier)
            }
        }
    }
}
