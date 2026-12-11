import CoreGraphics
import Foundation
@testable import MsgrAppShell
import MsgrCore
@testable import MsgrStorage
@testable import MsgrStoriesFeature
import SwiftUI
import XCTest

/// MSGR-23.24-IOS: the own-story viewer's top-left tile draws the account's profile picture, and the initials only
/// when there is none (or the stored bytes do not decode). Measured end to end — the production `makeStories` over a
/// real encrypted store holding a saved local profile and one own story, the production `StoryViewerView` rendered at
/// the artboard's 390 x 844 — so a break anywhere between `local_profile.avatar` and the pixels turns it red.
///
/// The story's background is `#1C2226`, the one unsaturated text-story background, so the only saturated pixels in
/// the header are the picture's.
@MainActor
final class OwnStoryViewerAvatarTests: XCTestCase {
    private static let size = CGSize(width: 390, height: 844)
    /// The header tile by the artboard's metrics: 12 pt in, centred in the 48 pt header that starts 68 pt down.
    private static let tile = CGRect(x: 12, y: 74, width: 36, height: 36)
    /// The header left of the name (which starts 58 pt in): the tile and the bars above it.
    private static let headerRegion = CGRect(x: 0, y: 60, width: 54, height: 64)
    /// Inside the tile and clear of its edge, where the initials' glyphs sit.
    private static let glyphBox = CGRect(x: 20, y: 84, width: 20, height: 16)

    /// The same 96 x 96 solid red JPEG the `-msgr-ui-test-stories-own-avatar` launch gives the account, taken from the
    /// production generator so this render proof and OwnStoryAvatarUITests draw one picture (MSGR-11.241-IOS).
    private static func redJPEG() throws -> Data {
        try XCTUnwrap(
            UITestStoryOwnAvatar.picture(arguments: [UITestStoryOwnAvatar.argument]),
            "the UI-test avatar generator gave no JPEG"
        )
    }

    /// The own viewer the Stories tab opens for an account whose saved profile holds `avatar`, drawn.
    private func renderOwnViewer(avatar: Data?) async throws -> AccentRender {
        let shell = try StoryViewerShell { _ in }
        defer { shell.remove() }
        let profiles = ProfileStore(database: shell.fixture.database)
        try profiles.ensureLocalProfileKey()
        try profiles.saveLocalProfile(name: ProfileName("Rosa Ortiz"), about: .empty, avatar: avatar, now: 1)
        let database = shell.fixture.database
        try StoryStore(database: database, now: AppEnvironment.storyNow).recordOwnPost(
            NewOwnStory(kind: .text, body: "Mine", background: "#1C2226", font: "display"),
            at: AppEnvironment.storyNow()
        )

        let stories = shell.environment.makeStories(credential: shell.fixture.credential)
        defer { stories.stop() }
        await stories.appear()
        await StoryViewerShell.wait("the own story was observed") { stories.ownStory != nil }
        stories.openOwnViewer()
        let viewer = try XCTUnwrap(stories.viewer)
        viewer.start()
        await StoryViewerShell.wait("the own viewer showed the story") {
            viewer.current != nil && !viewer.isLoadingRow
        }
        return try AccentRender.draw(StoryViewerView(model: viewer), size: Self.size, scheme: .dark)
    }

    /// Red before MSGR-23.24-IOS: the header always drew the initials over the tint, whatever the profile held.
    func testTheOwnViewerHeaderDrawsTheAccountsProfilePicture() async throws {
        let render = try await renderOwnViewer(avatar: Self.redJPEG())

        let drawn = try XCTUnwrap(
            render.fillBounds(in: Self.headerRegion, threshold: 0.2), "no picture drawn in the header"
        )
        AccentRender.assertRect(drawn, Self.tile, "the picture fills exactly the 36 pt tile")
        let centre = try XCTUnwrap(render.rgb(at: CGPoint(x: Self.tile.midX, y: Self.tile.midY)))
        XCTAssertGreaterThan(centre.red, 0.7, "the tile's centre is not the picture's red: \(centre)")
        XCTAssertLessThan(centre.green, 0.3, "the tile's centre is not the picture's red: \(centre)")
        XCTAssertLessThan(centre.blue, 0.3, "the tile's centre is not the picture's red: \(centre)")
        let glyph = try XCTUnwrap(render.brightest(in: Self.glyphBox))
        XCTAssertLessThan(glyph.luminance, 0.5, "the initials were drawn over the picture: \(glyph)")
    }

    func testWithoutAProfilePictureTheOwnViewerHeaderDrawsTheInitials() async throws {
        let render = try await renderOwnViewer(avatar: nil)
        try assertInitials(render)
    }

    /// Bytes that are not a JPEG never crash or blank the tile: it falls back to the initials.
    func testUndecodableStoredBytesDrawTheInitials() async throws {
        let render = try await renderOwnViewer(avatar: Data("not a jpeg".utf8))
        try assertInitials(render)
    }

    private func assertInitials(_ render: AccentRender) throws {
        XCTAssertNil(
            render.fillBounds(in: Self.headerRegion, threshold: 0.2), "a picture was drawn in the header"
        )
        try AccentRender.assertSample(
            render.rgb(at: CGPoint(x: 15, y: 92)), is: StoryViewerStyle.tint(0).background, .dark,
            "the tile edge is the initials' tint"
        )
        let glyph = try XCTUnwrap(render.brightest(in: Self.glyphBox))
        XCTAssertGreaterThan(glyph.luminance, 0.8, "the initials' glyph is not drawn: \(glyph)")
    }
}
