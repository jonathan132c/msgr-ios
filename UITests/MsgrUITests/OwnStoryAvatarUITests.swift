import XCTest

/// MSGR-23.24-IOS: the own story viewer's 36 pt header tile, read from a screenshot (the tile is hidden from
/// VoiceOver, so XCUITest cannot see it). A Stories launch whose account holds a profile picture
/// (`-msgr-ui-test-stories-own-avatar`, a solid red JPEG) draws that picture in the tile; without it the tile draws
/// the initials on the row's tint. Block screenshots is off in the store (`-msgr-ui-test-stories-screenshots-off`),
/// so the screenshot shows the viewer's own pixels. The story clock is the DEBUG `UITestStoryClock`, which never
/// moves by itself, so the story stays open.
final class OwnStoryAvatarUITests: XCTestCase {
    /// `MsgrStoryViewerMetric.avatarSize` / `headerGap`: the tile ends one gap before the name and is 36 pt square.
    private static let tileSize: CGFloat = 36
    private static let headerGap: CGFloat = 10

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testOwnViewerShowsTheProfilePicture() throws {
        let (screenshot, tile) = try openOwnViewerTile(withPicture: true, attachment: "own-story-avatar-picture")
        for (what, point) in Self.edgeMidpoints(of: tile) {
            let rgb = try XCTUnwrap(screenshot.pixel(at: point), "\(what): no pixel at \(point)")
            XCTAssertTrue(Self.isRed(rgb), "the tile's \(what) is \(rgb), not the profile picture's red")
        }
    }

    @MainActor
    func testOwnViewerWithoutAPictureShowsTheInitials() throws {
        let (screenshot, tile) = try openOwnViewerTile(withPicture: false, attachment: "own-story-avatar-initials")
        for (what, point) in Self.edgeMidpoints(of: tile) {
            let rgb = try XCTUnwrap(screenshot.pixel(at: point), "\(what): no pixel at \(point)")
            XCTAssertFalse(Self.isRed(rgb), "the tile's \(what) is \(rgb): a picture was drawn with none set")
        }
        let glyph = try XCTUnwrap(
            Self.brightest(in: tile.insetBy(dx: 9, dy: 9), of: screenshot), "no pixels in the tile's inner box"
        )
        XCTAssertTrue(glyph.allSatisfy { $0 >= 200 }, "the initials' glyph is \(glyph), not white")
    }

    /// Posts a text story, opens it from the My story card and returns a screenshot of the open viewer with the header
    /// tile's frame — derived from the name and subtitle frames, which are read BEFORE the screenshot (the query waits
    /// for the cover's presentation to finish) and checked unchanged after it.
    @MainActor
    private func openOwnViewerTile(withPicture: Bool, attachment name: String) throws -> (CallScreenshot, CGRect) {
        var arguments = ["-msgr-ui-test-stories-screenshots-off"]
        if withPicture {
            arguments.append("-msgr-ui-test-stories-own-avatar")
        }
        let app = StoryComposerScreen.openStoriesTab(arguments: arguments)
        let card = MyStoryCardScreen(app: app)
        card.post("Avatar check")
        card.expectActive(preview: "Avatar check")
        card.image.tap()

        let viewer = StoryViewerScreen(app: app)
        viewer.expectName("My story")
        let nameFrame = viewer.element("story-viewer-name").frame
        let subtitleFrame = viewer.element("story-viewer-subtitle").frame
        let shot = XCUIScreen.main.screenshot()
        let attached = XCTAttachment(screenshot: shot)
        attached.name = name
        attached.lifetime = .keepAlways
        XCTContext.runActivity(named: name) { $0.add(attached) }
        XCTAssertEqual(viewer.element("story-viewer-name").frame, nameFrame, "the header moved during the screenshot")

        let centreY = (nameFrame.minY + subtitleFrame.maxY) / 2
        let tile = CGRect(
            x: nameFrame.minX - Self.headerGap - Self.tileSize, y: centreY - Self.tileSize / 2,
            width: Self.tileSize, height: Self.tileSize
        )
        return try (XCTUnwrap(CallScreenshot(shot.image), "screenshot not decodable"), tile)
    }

    /// The middle of each edge of `tile`, 3 pt inside it: clear of the rounded corners and of the initials' glyph.
    private static func edgeMidpoints(of tile: CGRect) -> [(String, CGPoint)] {
        [
            ("top edge", CGPoint(x: tile.midX, y: tile.minY + 3)),
            ("bottom edge", CGPoint(x: tile.midX, y: tile.maxY - 3)),
            ("left edge", CGPoint(x: tile.minX + 3, y: tile.midY)),
            ("right edge", CGPoint(x: tile.maxX - 3, y: tile.midY)),
        ]
    }

    /// Red clearly above green and blue: the generated picture (0.88, 0.08, 0.08), not the olive tint or the green.
    private static func isRed(_ rgb: [Int]) -> Bool {
        rgb[0] >= 180 && rgb[1] <= 80 && rgb[2] <= 80
    }

    /// The brightest pixel (highest channel sum) inside `rect`, in points.
    private static func brightest(in rect: CGRect, of screenshot: CallScreenshot) -> [Int]? {
        var brightest: [Int]?
        let step = 1 / screenshot.scale
        for y in stride(from: rect.minY, to: rect.maxY, by: step) {
            for x in stride(from: rect.minX, to: rect.maxX, by: step) {
                guard let rgb = screenshot.pixel(at: CGPoint(x: x, y: y)) else { continue }
                if brightest.map({ rgb.reduce(0, +) > $0.reduce(0, +) }) ?? true {
                    brightest = rgb
                }
            }
        }
        return brightest
    }
}
