import AppKit
import MsgrDesign
@testable import MsgrStoriesFeature
import SwiftUI
import XCTest

/// MSGR-11.166-IOS: the Stories avatar is a fixed 56 pt tile, so its initials are capped at their design size
/// (`StoriesStyle.initialsFont`) instead of growing with Dynamic Type like the row name. `swift test` runs on macOS,
/// where `MsgrFont.scaled` is a plain `Font.custom` that never scales, so the cap itself is UIKit-only; these pin the
/// cap's value and that the capped initials fit inside the filled tile.
@MainActor
final class StoryAvatarInitialsTests: XCTestCase {
    func testTheInitialsAreCappedAtTheRowNameSize() {
        XCTAssertEqual(StoriesStyle.initialsMaxSize, 16)
        XCTAssertEqual(StoriesStyle.initialsMaxSize, StoriesStyle.nameSize)
    }

    func testTwoWideInitialsAtTheCapFitInsideTheFilledTile() {
        let interior = StoriesStyle.avatarSize - 2 * StoriesStyle.avatarInset
        let initials = NSHostingView(rootView: Text("WM").font(StoriesStyle.initialsFont)).fittingSize
        XCTAssertGreaterThan(initials.width, 0, "the initials did not lay out")
        XCTAssertLessThanOrEqual(initials.width, interior)
        XCTAssertLessThanOrEqual(initials.height, interior)
    }
}
