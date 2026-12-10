import CoreGraphics
import Foundation
import ImageIO
@testable import MsgrAppShell
@testable import MsgrStorage
@testable import MsgrStoriesFeature
import XCTest

/// MSGR-23.17-IOS: what a successful post records as the account's own story — a text story's wire values, a photo's
/// stored photo re-encoded from pixels only (no GPS / EXIF / TIFF survives), a video's kind and caption — and that a
/// sender which cannot send records nothing.
@MainActor
final class OwnStoryRecorderTests: XCTestCase {
    private static var gpsFixture: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/gps-exif.jpg")
    }

    private static func properties(_ data: Data) throws -> [CFString: Any] {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        return try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    }

    func testATextPayloadRecordsItsWireValues() {
        let payload = StoryComposePayload(
            body: "First story", background: "#1F5F8B", font: "mono", link: "https://a.example",
            audience: .group(id: StoriesFixture.group)
        )
        XCTAssertEqual(
            OwnStoryRecorder.ownStory(payload),
            NewOwnStory(
                kind: .text, body: "First story", background: "#1F5F8B", font: "mono", linkURL: "https://a.example"
            )
        )
    }

    func testTheStoredPhotoCarriesNoMetadata() throws {
        let original = try Data(contentsOf: Self.gpsFixture)
        XCTAssertNotNil(try Self.properties(original)[kCGImagePropertyGPSDictionary], "the fixture lost its GPS")
        let payload = StoryComposePayload(
            body: "", background: "#3E6B14", font: "display", link: nil,
            media: StoryMedia(kind: .photo, content: .data(original), contentType: "image/jpeg"), caption: "Beach"
        )

        let story = OwnStoryRecorder.ownStory(payload)

        XCTAssertEqual(story.kind, .photo)
        XCTAssertEqual(story.caption, "Beach")
        XCTAssertNil(story.body)
        let preview = try Self.properties(XCTUnwrap(story.preview))
        XCTAssertNil(preview[kCGImagePropertyGPSDictionary])
        XCTAssertNil(preview[kCGImagePropertyExifDictionary])
        XCTAssertNil(preview[kCGImagePropertyTIFFDictionary])
    }

    func testALargePhotoIsDownscaledToThePreviewEdge() throws {
        let preview = try XCTUnwrap(OwnStoryRecorder.preview(.data(UITestFixtureMedia.photo())))
        let properties = try Self.properties(preview)
        let width = try XCTUnwrap(properties[kCGImagePropertyPixelWidth] as? Int)
        let height = try XCTUnwrap(properties[kCGImagePropertyPixelHeight] as? Int)
        let source = try Self.properties(UITestFixtureMedia.photo())
        let sourceWidth = try XCTUnwrap(source[kCGImagePropertyPixelWidth] as? Int)
        let sourceHeight = try XCTUnwrap(source[kCGImagePropertyPixelHeight] as? Int)
        XCTAssertEqual(max(width, height), min(max(sourceWidth, sourceHeight), OwnStoryRecorder.previewPixelSize))
    }

    func testAVideoRecordsItsKindAndCaptionButNoPreview() {
        let payload = StoryComposePayload(
            body: "", background: "#3E6B14", font: "display", link: nil,
            media: StoryMedia(
                kind: .video, content: .file(URL(fileURLWithPath: "/nonexistent.mov")), contentType: "video/quicktime",
                durationMilliseconds: 1000
            )
        )
        XCTAssertEqual(OwnStoryRecorder.ownStory(payload), NewOwnStory(kind: .video))
    }

    func testUndecodableBytesGiveNoPreview() {
        XCTAssertNil(OwnStoryRecorder.preview(.data(Data("not an image".utf8))))
    }

    /// Without a sender (no credential, not a UI-test launch) the post throws before anything is recorded.
    func testASenderThatCannotSendRecordsNothing() async throws {
        let shell = try StoryViewerShell { _ in }
        defer { shell.remove() }
        let database = shell.fixture.database
        let sender = StoryPostSender(
            resolve: nil,
            makeGroups: { GroupStore(database: database) },
            makeLists: { StoryListStore(database: database) },
            makeMessages: { MessageStore(database: database) },
            ownAci: "",
            recorder: OwnStoryRecorder(makeStore: { StoryStore(database: database) }, now: { StoriesFixture.now })
        )

        do {
            try await sender.post(StoryComposePayload(body: "x", background: "#3E6B14", font: "display", link: nil))
            XCTFail("a post without a sender succeeded")
        } catch {
            XCTAssertEqual(error as? StoryPostFailure, .unavailable)
        }
        XCTAssertTrue(try StoryStore(database: database, now: { StoriesFixture.now }).ownStories().isEmpty)
    }
}
