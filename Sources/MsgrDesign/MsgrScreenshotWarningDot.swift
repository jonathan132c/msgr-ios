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
    private let isAccessibilityHidden: Bool

    /// - Parameters:
    ///   - diameter: the warn circle's diameter (`MsgrMetric.screenshotDotDiameter(avatar:)`).
    ///   - identifier: the accessibility identifier of the warn circle's element.
    ///   - accessibilityHidden: MSGR-11.277-IOS: draw the dot but make it NO accessibility element (no label, no
    ///     identifier), for a caller whose own one label names the flag. An ancestor's `.accessibilityHidden` does
    ///     not remove the dot's explicit element from the iOS accessibility tree, so the choice is made here.
    public init(diameter: CGFloat, identifier: String, accessibilityHidden: Bool = false) {
        self.diameter = diameter
        self.identifier = identifier
        isAccessibilityHidden = accessibilityHidden
    }

    public var body: some View {
        // The element is the warn circle alone, identified BEFORE the ring is attached: an element (or identifier)
        // that also held the ring reported the ring's bounds, `screenshotDotRing` outside the avatar's corner
        // (ScreenshotWarningDotUITests).
        Circle()
            .fill(MsgrColor.warn)
            .frame(width: diameter, height: diameter)
            .modifier(DotAccessibility(identifier: identifier, isHidden: isAccessibilityHidden))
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

/// The warn circle's accessibility: one "Allows screenshots" image element, or (hidden) none at all.
private struct DotAccessibility: ViewModifier {
    let identifier: String
    let isHidden: Bool

    func body(content: Content) -> some View {
        if isHidden {
            content.accessibilityHidden(true)
        } else {
            content
                .accessibilityElement(children: .ignore)
                .accessibilityAddTraits(.isImage)
                .accessibilityLabel(MsgrScreenshotWarningDot.label)
                .accessibilityIdentifier(identifier)
        }
    }
}

public extension View {
    /// Draws the warning dot at this person avatar's top-left corner when `shows` (and nothing at all otherwise),
    /// for an avatar `avatarSize` points across. Unlike `msgrVerifiedAvatar` the dot is NOT hidden from
    /// accessibility unless `accessibilityHidden` (MSGR-11.277-IOS), so apply it OUTSIDE any `.accessibilityHidden`
    /// on the tile. `identifier` names the element for UI tests, and its frame is recorded under the same name for
    /// hosted tests.
    func msgrScreenshotWarningDot(
        _ shows: Bool, avatarSize: CGFloat, identifier: String, accessibilityHidden: Bool = false
    ) -> some View {
        overlay(alignment: .topLeading) {
            if shows {
                MsgrScreenshotWarningDot(
                    diameter: MsgrMetric.screenshotDotDiameter(avatar: avatarSize),
                    identifier: identifier,
                    accessibilityHidden: accessibilityHidden
                )
                .msgrTestFrame(identifier)
            }
        }
    }
}
