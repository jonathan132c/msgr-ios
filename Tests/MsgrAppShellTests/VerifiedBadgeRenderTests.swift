import MsgrDesign
import SwiftUI
import XCTest

/// MSGR-27.13-IOS AC5: the verified seal (MSGR-30.1-IOS `MsgrVerifiedBadge`) DRAWN in both themes, measured in the
/// rendered pixels against the tokens as the same pipeline draws them: the seal is the accent fade (its top-leading
/// interior on the `accent1` end, its bottom-trailing interior on the `accent2` end, both on the fade), the checkmark
/// `onAccent`, and the ring around it the theme `background`. The seal is drawn 96 pt wide (4 pt per unit of its
/// 24-unit artboard) at (8, 8) over a flat `warn` backdrop, so the background-coloured ring shows against something.
@MainActor
final class VerifiedBadgeRenderTests: XCTestCase {
    private static let origin: CGFloat = 8
    private static let unit: CGFloat = 4

    /// A point of the seal's 24-unit artboard in the render.
    private static func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: origin + unit * x, y: origin + unit * y)
    }

    func testTheSealIsTheAccentFadeWithAnOnAccentCheckAndABackgroundRingInBothThemes() throws {
        let side = 24 * Self.unit
        let canvas = ZStack(alignment: .topLeading) {
            MsgrColor.warn
            MsgrVerifiedBadge().frame(width: side, height: side).offset(x: Self.origin, y: Self.origin)
        }
        for scheme in [ColorScheme.light, .dark] {
            let size = CGSize(width: side + 16, height: side + 16)
            let render = try AccentRender.draw(canvas, size: size, scheme: scheme)
            let accent1 = try AccentRender.swatch(MsgrColor.accent1, scheme)
            let accent2 = try AccentRender.swatch(MsgrColor.accent2, scheme)

            // The seal: clear of the check, top-leading and bottom-trailing.
            let topLeading = try XCTUnwrap(render.rgb(at: Self.point(6, 7)))
            let bottomTrailing = try XCTUnwrap(render.rgb(at: Self.point(18, 17)))
            for (name, sample) in [("top-leading", topLeading), ("bottom-trailing", bottomTrailing)] {
                XCTAssertLessThan(
                    sample.distance(toSegmentFrom: accent1, to: accent2), AccentRender.tolerance,
                    "seal \(name) in \(scheme): \(sample) is not on the fade \(accent1) → \(accent2)"
                )
            }
            XCTAssertLessThan(
                topLeading.distance(to: accent1), topLeading.distance(to: accent2), "seal top-leading in \(scheme)"
            )
            XCTAssertLessThan(
                bottomTrailing.distance(to: accent2), bottomTrailing.distance(to: accent1),
                "seal bottom-trailing in \(scheme)"
            )
            XCTAssertGreaterThan(
                topLeading.distance(to: bottomTrailing), accent1.distance(to: accent2) / 3,
                "the seal is flat, not the fade, in \(scheme)"
            )

            // The checkmark: the middle of its long stroke.
            try AccentRender.assertSample(
                render.rgb(at: Self.point(13.5, 12.2)), is: MsgrColor.onAccent, scheme, "check"
            )

            // The ring: just outside the seal's top and leading edges, inside the 3-unit stroke; then the backdrop.
            for (name, ring) in [("top", Self.point(12, 0.45)), ("leading", Self.point(0.9, 12))] {
                try AccentRender.assertSample(render.rgb(at: ring), is: MsgrColor.background, scheme, "ring \(name)")
            }
            try AccentRender.assertSample(render.rgb(at: CGPoint(x: 2, y: 2)), is: MsgrColor.warn, scheme, "backdrop")
        }
    }
}
