import MsgrCore
@testable import MsgrStoriesFeature
import XCTest

/// MSGR-11.178-IOS: on the Photo tab Post waits for the canvas to decode the picked photo. Until then the canvas is
/// empty, and a photo the bounded decoder rejects must never be posted unseen; a video needs no decode.
@MainActor
final class StoryComposerPhotoDecodeTests: XCTestCase {
    private final class Relay: @unchecked Sendable {
        private let lock = NSLock()
        private var posts: [StoryComposePayload] = []

        var recorded: [StoryComposePayload] {
            lock.withLock { posts }
        }

        var seams: StoryComposeSeams {
            StoryComposeSeams(post: { [self] payload in
                lock.withLock { posts.append(payload) }
            })
        }
    }

    private let photo = StoryMedia(kind: .photo, content: .data(Data([0xFF, 0xD8, 0xFF])), contentType: "image/jpeg")
    private let other = StoryMedia(kind: .photo, content: .data(Data([0x89, 0x50])), contentType: "image/png")

    private func model(_ relay: Relay = Relay(), tab: StoryComposerTab = .photo) -> StoryComposerModel {
        StoryComposerModel(seams: relay.seams, initialTab: tab)
    }

    func testPostWaitsForThePickedPhotoToDecode() {
        let model = model()
        XCTAssertTrue(model.pick(photo))
        XCTAssertFalse(model.canPost, "Post was enabled before the photo was decoded")
        model.photoDecoded(photo)
        XCTAssertTrue(model.canPost)
    }

    func testAPostBeforeTheDecodeSendsNothing() async {
        let relay = Relay()
        let model = model(relay)
        model.pick(photo)
        await model.post()
        XCTAssertTrue(relay.recorded.isEmpty, "an undecoded photo was posted")
        XCTAssertEqual(model.pickedMedia, photo)
    }

    func testADecodeReportForAReplacedPhotoDoesNotEnablePost() {
        let model = model()
        model.pick(photo)
        model.pick(other)
        model.photoDecoded(photo)
        XCTAssertFalse(model.canPost, "a stale decode of the replaced photo enabled Post")
        model.photoDecoded(other)
        XCTAssertTrue(model.canPost)
    }

    func testANewPickWaitsForItsOwnDecode() {
        let model = model()
        model.pick(photo)
        model.photoDecoded(photo)
        model.pick(other)
        XCTAssertFalse(model.canPost, "the previous photo's decode carried over to a new pick")
    }

    func testReleasingThePhotoForgetsItsDecode() {
        let model = model()
        model.pick(photo)
        model.photoDecoded(photo)
        model.selectTab(.video)
        XCTAssertNil(model.decodedPhoto)
        model.selectTab(.photo)
        model.pick(photo)
        XCTAssertFalse(model.canPost, "a released photo's decode enabled Post for the next pick")
    }

    func testAVideoNeedsNoDecode() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("story-\(UUID().uuidString).mov")
        try Data([1, 2, 3]).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let model = model(tab: .video)
        XCTAssertTrue(model.pick(StoryMedia(
            kind: .video, content: .file(url), contentType: "video/quicktime", durationMilliseconds: 12000
        )))
        XCTAssertTrue(model.canPost)
    }
}
