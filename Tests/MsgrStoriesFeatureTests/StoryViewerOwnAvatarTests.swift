import Foundation
import MsgrDesign
@testable import MsgrStorage
@testable import MsgrStoriesFeature
import SwiftUI
import XCTest

/// MSGR-23.24-IOS: the viewer header's tile is the shared `MsgrAvatarView` — the row's profile picture when it carries
/// one that decodes, the initials otherwise (no picture, bytes that are not a JPEG, or any received row, which is built
/// without one). The measured render over the production store is the shell's `OwnStoryViewerAvatarTests`.
@MainActor
final class StoryViewerOwnAvatarTests: XCTestCase {
    private func ownRow(picture: Data?) -> StoryViewerModel.Row {
        StoryViewerModel.Row(id: StoryStore.ownRowID, name: "My story", initials: "RO", tintIndex: 0, picture: picture)
    }

    private func headerTile(_ row: StoryViewerModel.Row) -> MsgrAvatarView<some View> {
        StoryViewerHeader.avatarTile(for: row)
    }

    func testAnOwnRowCarryingAPictureDrawsIt() throws {
        let avatar = try headerTile(ownRow(picture: StoryAvatarFixture.jpeg()))
        XCTAssertEqual(avatar.state, .image)
        XCTAssertEqual(avatar.state.identifier(prefix: "story-viewer"), "story-viewer-avatar-image")
    }

    func testAnOwnRowWithoutAPictureDrawsTheInitials() {
        let avatar = headerTile(ownRow(picture: nil))
        XCTAssertEqual(avatar.state, .initials)
        XCTAssertEqual(avatar.state.identifier(prefix: "story-viewer"), "story-viewer-avatar-initials")
    }

    /// A corrupt stored picture never crashes or blanks the tile: it falls back to the initials.
    func testBytesThatAreNotAJPEGDrawTheInitials() {
        XCTAssertEqual(headerTile(ownRow(picture: Data("not a jpeg".utf8))).state, .initials)
        XCTAssertEqual(headerTile(ownRow(picture: Data())).state, .initials)
        XCTAssertEqual(headerTile(ownRow(picture: Data([0xFF, 0xD8]))).state, .initials)
    }

    /// A received row (built as the Stories list builds it) has no picture, so its tile keeps the initials.
    func testAReceivedRowBuiltWithoutAPictureDrawsTheInitials() {
        let received = StoryViewerModel.Row(id: "mara", name: "Mara Okafor", initials: "MO", tintIndex: 2)
        XCTAssertNil(received.picture)
        XCTAssertEqual(headerTile(received).state, .initials)
    }

    func testARowsPictureIsPartOfItsIdentity() throws {
        let picture = try StoryAvatarFixture.jpeg()
        XCTAssertNotEqual(ownRow(picture: picture), ownRow(picture: nil))
        XCTAssertEqual(ownRow(picture: picture), ownRow(picture: picture))
    }

    /// The labels are the shared tile's required inputs; the header hides the tile from VoiceOver, so they are pinned
    /// here rather than read out.
    func testTheTileLabelsUseTheChatRowsWording() {
        XCTAssertEqual(StoryViewerPresenter.avatarPictureLabel(name: "My story"), "My story, profile picture")
        XCTAssertEqual(StoryViewerPresenter.avatarPlaceholderLabel(name: "My story"), "My story, no profile picture")
    }
}
