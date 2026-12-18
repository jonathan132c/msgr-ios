#if canImport(AppKit)
    import AppKit
    import Foundation
    @testable import MsgrConversationFeature
    import MsgrDesign
    import SwiftUI
    import XCTest

    /// MSGR-33.7-IOS AC3: the shared avatar view hosted in an AppKit window. A tile whose stored flag is true draws the
    /// "Allows screenshots" dot at its MEASURED top-left corner (the dot's frame origin equals the avatar's, its
    /// diameter 25 % of the avatar and at least 8 pt); false, absent and every group avatar draw none. The member
    /// tile of Group info draws it through the same modifier, outside its own hidden modifier.
    @MainActor
    final class ScreenshotWarningDotRenderTests: XCTestCase {
        private var window: NSWindow?

        override func setUp() async throws {
            MsgrTestProbe.reset()
            MsgrTestProbe.isRecording = true
        }

        override func tearDown() async throws {
            MsgrTestProbe.isRecording = false
            MsgrTestProbe.onChange = nil
            MsgrTestProbe.reset()
            window?.close()
            window = nil
        }

        /// Hosts `view` padded by 12 pt on every side, so the 2 pt ring outside the tile's corner is on screen.
        private func host(_ view: some View, size: CGSize = CGSize(width: 220, height: 220)) {
            let root = AnyView(view.padding(12).frame(width: size.width, height: size.height, alignment: .topLeading))
            let hosting = NSHostingView(rootView: root)
            let window = NSWindow(
                contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentView = hosting
            hosting.layoutSubtreeIfNeeded()
            self.window = window
        }

        private func waitForProbe(_ description: String, _ condition: @escaping @MainActor () -> Bool) async {
            let expectation = expectation(description: description)
            let waiter = ProbeWaiter(condition: condition, expectation: expectation)
            MsgrTestProbe.onChange = { waiter.check() }
            waiter.check()
            await fulfillment(of: [expectation], timeout: 10)
            MsgrTestProbe.onChange = nil
        }

        private func avatar(_ prefix: String, size: CGFloat, allowed: Bool, hidden: Bool = false) -> some View {
            MsgrAvatarView(
                picture: nil,
                size: size,
                cornerRadius: size / 4,
                identifierPrefix: prefix,
                pictureLabel: "picture",
                placeholderLabel: "initials",
                accessibilityHidden: hidden,
                screenshotsAllowed: allowed
            ) {
                Color.gray.frame(width: size, height: size)
            }
            .msgrTestFrame("avatar-\(prefix)")
        }

        func testTheDotIsMeasuredAtTheAvatarsTopLeftAtThreeSizes() async throws {
            for (size, diameter) in [(CGFloat(24), CGFloat(8)), (40, 10), (96, 24)] {
                MsgrTestProbe.reset()
                let prefix = "tile\(Int(size))"
                host(avatar(prefix, size: size, allowed: true))
                await waitForProbe("the avatar and its dot are measured") {
                    MsgrTestProbe.frames["avatar-\(prefix)"] != nil
                        && MsgrTestProbe.frames["\(prefix)-screenshot-dot"] != nil
                }
                let tile = try XCTUnwrap(MsgrTestProbe.frames["avatar-\(prefix)"])
                let dot = try XCTUnwrap(MsgrTestProbe.frames["\(prefix)-screenshot-dot"])
                XCTAssertEqual(dot.minX, tile.minX, accuracy: 0.5, "left edge at \(size)")
                XCTAssertEqual(dot.minY, tile.minY, accuracy: 0.5, "top edge at \(size)")
                XCTAssertEqual(dot.width, diameter, accuracy: 0.5, "diameter at \(size)")
                XCTAssertEqual(dot.height, diameter, accuracy: 0.5, "height at \(size)")
                XCTAssertEqual(tile.width, size, accuracy: 0.5)
            }
        }

        func testADotIsDrawnEvenWhenTheTileIsHiddenFromAccessibility() async {
            host(avatar("hidden", size: 48, allowed: true, hidden: true))
            await waitForProbe("the dot is measured") { MsgrTestProbe.frames["hidden-screenshot-dot"] != nil }
            XCTAssertEqual(MsgrScreenshotWarningDot.label, "Allows screenshots")
        }

        func testAFalseFlagDrawsNoDot() async {
            host(avatar("off", size: 48, allowed: false))
            await waitForProbe("the avatar is measured") { MsgrTestProbe.frames["avatar-off"] != nil }
            XCTAssertNil(MsgrTestProbe.frames["off-screenshot-dot"], "a false (absent / unreadable) flag drew a dot")
        }

        func testAGroupAvatarNeverDrawsTheDot() async {
            host(
                GroupInfoHeroAvatar(picture: nil, initials: "TU", tintIndex: 2, name: "Tenants Union")
                    .msgrTestFrame("group-hero-tile")
            )
            await waitForProbe("the hero tile is measured") { MsgrTestProbe.frames["group-hero-tile"] != nil }
            XCTAssertNil(MsgrTestProbe.frames["group-hero-screenshot-dot"], "a group avatar drew the dot")
        }

        func testAGroupMemberTileDrawsTheDotOnlyForAFlaggedMember() async throws {
            let flagged = GroupInfoMember(
                id: "flagged", name: "Ines", label: nil, isAdmin: false, isSelf: false, screenshotsAllowed: true
            )
            let plain = GroupInfoMember(id: "plain", name: "Priya", label: nil, isAdmin: false, isSelf: false)
            host(
                VStack(alignment: .leading) {
                    GroupMemberAvatar.pushed(flagged)
                    GroupMemberAvatar.pushed(plain)
                }
            )
            await waitForProbe("both tiles are measured") {
                MsgrTestProbe.frames["group-member-avatar-flagged"] != nil
                    && MsgrTestProbe.frames["group-member-avatar-plain"] != nil
            }
            let tile = try XCTUnwrap(MsgrTestProbe.frames["group-member-avatar-flagged"])
            let dot = try XCTUnwrap(MsgrTestProbe.frames["group-member-screenshot-dot-flagged"])
            XCTAssertEqual(dot.minX, tile.minX, accuracy: 0.5)
            XCTAssertEqual(dot.minY, tile.minY, accuracy: 0.5)
            XCTAssertEqual(dot.width, 10, accuracy: 0.5, "25 % of the 40 pt tile")
            XCTAssertNil(MsgrTestProbe.frames["group-member-screenshot-dot-plain"], "an unflagged member drew the dot")
        }
    }
#endif
