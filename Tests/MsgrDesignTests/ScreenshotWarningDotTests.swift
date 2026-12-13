#if canImport(AppKit)
    import AppKit
    import Foundation
    @testable import MsgrDesign
    import SwiftUI
    import XCTest

    /// MSGR-33.7-IOS AC3: the one avatar view draws the warning dot at its top-left corner when the person's stored
    /// flag is true — an element labelled "Allows screenshots" — and nothing for false, absent or unreadable (all
    /// arrive at the view as false) or for a group avatar (whose callers pass false). Presence and MEASURED LAYOUT
    /// are separate assertions: the dot's frame is compared with the tile's own at three sizes, including the 8 pt
    /// clamp. Absence is asserted only AFTER the tile is found, which proves the tree was built.
    @MainActor
    final class ScreenshotWarningDotTests: XCTestCase {
        private static let label = "Allows screenshots"

        private func render(size: CGFloat, allowsScreenshots: Bool, hidden: Bool = false) throws -> AvatarRender {
            try AvatarRender(
                MsgrAvatarView(
                    picture: nil,
                    size: size,
                    cornerRadius: size / 2,
                    identifierPrefix: "probe",
                    pictureLabel: "picture",
                    placeholderLabel: "initials",
                    allowsScreenshots: allowsScreenshots,
                    accessibilityHidden: hidden
                ) { Color.clear }
                    .padding(40)
                    // The dot's ring overflows the tile by 2 pt; the padding keeps the whole thing inside the window.
                    .frame(width: 240, height: 240)
            )
        }

        // MARK: - Presence

        func testAPersonTileWithAStoredTrueFlagHasAnAllowsScreenshotsElement() async throws {
            let render = try render(size: 48, allowsScreenshots: true)
            defer { render.close() }

            let dot = await render.waitFor("probe-screenshot-warning")
            XCTAssertNotNil(dot, "no warning dot for a stored true flag")
            XCTAssertEqual(dot.flatMap(AvatarRender.label(of:)), Self.label)
            XCTAssertEqual(MsgrScreenshotWarningDot.label, Self.label)
            XCTAssertNotNil(render.element("probe-avatar-initials"), "the tile itself is still there")
        }

        /// Clauses 3c to 3e: false, absent and unreadable are the same `false` at the view; there is no element, and
        /// the
        /// tile is found first so absence means "not drawn", not "the tree never built".
        func testAFalseFlagHasNoElement() async throws {
            let render = try render(size: 48, allowsScreenshots: false)
            defer { render.close() }

            let tile = await render.waitFor("probe-avatar-initials")
            XCTAssertNotNil(tile, "the tile never reached the tree, so absence proves nothing")
            XCTAssertNil(render.element("probe-screenshot-warning"), "a dot for a false flag")
        }

        /// The chat row hides its tile from VoiceOver (one stop): the dot, applied after `accessibilityHidden`, is
        /// still
        /// its own element, while the hidden tile is not in the tree.
        func testTheDotStaysReachableWhenTheTileIsHiddenFromAccessibility() async throws {
            let render = try render(size: 48, allowsScreenshots: true, hidden: true)
            defer { render.close() }

            let dot = await render.waitFor("probe-screenshot-warning")
            XCTAssertNotNil(dot, "hiding the tile hid the dot")
            XCTAssertNil(render.element("probe-avatar-initials"), "the tile is no longer hidden")
        }

        /// A group avatar never carries the dot: its callers pass false, so the modifier draws nothing.
        func testTheModifierDrawsNothingForANonPerson() async throws {
            let render = try AvatarRender(
                Color.clear.frame(width: 48, height: 48)
                    .accessibilityIdentifier("group-tile")
                    .msgrScreenshotWarning(false, avatarSize: 48, identifierPrefix: "group")
                    .padding(40)
            )
            defer { render.close() }

            _ = await render.waitFor("group-tile")
            XCTAssertNil(render.element("group-screenshot-warning"))
        }

        // MARK: - Measured layout

        /// Clause 3b: the dot's top-left is the tile's top-left (minX equal, top edge equal) and its width is 25 % of
        /// the tile, at least 8 pt — checked at 24 (the clamp), 48 and 120 pt.
        func testTheDotIsAtTheTilesTopLeftAndSizedByTheRatioWithAnEightPointFloor() async throws {
            for (size, expected) in [(24.0, 8.0), (48.0, 12.0), (120.0, 30.0)] as [(CGFloat, CGFloat)] {
                let render = try render(size: size, allowsScreenshots: true)
                defer { render.close() }

                let dotNode = await render.waitFor("probe-screenshot-warning")
                let tileNode = await render.waitFor("probe-avatar-initials")
                let dot = try XCTUnwrap(dotNode.flatMap(AvatarRender.frame(of:)), "size \(size): no dot frame")
                let tile = try XCTUnwrap(tileNode.flatMap(AvatarRender.frame(of:)), "size \(size): no tile frame")

                XCTAssertEqual(tile.width, size, accuracy: 0.5, "size \(size): the tile is not the size asked for")
                XCTAssertEqual(dot.minX, tile.minX, accuracy: 0.5, "size \(size): the dot is not at the left edge")
                XCTAssertEqual(dot.maxY, tile.maxY, accuracy: 0.5, "size \(size): the dot is not at the top edge")
                XCTAssertEqual(dot.width, expected, accuracy: 0.5, "size \(size): the dot is not \(expected) pt")
                XCTAssertEqual(dot.height, dot.width, accuracy: 0.5, "size \(size): the dot is not round")
            }
        }

        // MARK: - Tokens

        func testTheDotGeometryTokens() {
            XCTAssertEqual(MsgrMetric.screenshotWarningRatio, 0.25)
            XCTAssertEqual(MsgrMetric.screenshotWarningMinDiameter, 8)
            XCTAssertEqual(MsgrMetric.screenshotWarningRing, 2)
            XCTAssertEqual(MsgrMetric.screenshotWarningDiameter(avatarSize: 24), 8, "the clamp")
            XCTAssertEqual(MsgrMetric.screenshotWarningDiameter(avatarSize: 32), 8, "exactly at the clamp")
            XCTAssertEqual(MsgrMetric.screenshotWarningDiameter(avatarSize: 48), 12)
            XCTAssertEqual(MsgrMetric.screenshotWarningDiameter(avatarSize: 120), 30)
            XCTAssertEqual(MsgrScreenshotWarningDot.identifier(prefix: "chat-row-c"), "chat-row-c-screenshot-warning")
        }
    }
#endif
