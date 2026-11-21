import Foundation
@testable import MsgrStorage
@testable import MsgrStoriesFeature
import XCTest

/// MSGR-23.12-IOS: photo / video stories in the model — the seam's file, its release, a failure's 5 s, a video's own
/// duration — and the link chip's hand-off — over StoriesFixture's media row (Sam Ito: link, photo, video).
@MainActor
final class StoryViewerMediaModelTests: XCTestCase {
    private var rig: StoryViewerRig?

    override func setUp() async throws {
        rig = try StoryViewerRig(media: true)
    }

    override func tearDown() async throws {
        rig?.close()
        rig = nil
    }

    func testAPhotoAsksTheSeamForItsPointerAndReleasesTheFileWhenItStopsShowing() async throws {
        let rig = try XCTUnwrap(rig)
        let file = URL(fileURLWithPath: "/tmp/story-photo.jpg")
        rig.seams.mediaResult = .success(file)
        let model = try await rig.viewer(at: "Sam Ito")
        XCTAssertEqual(model.index, 0)
        model.next()
        await rig.settle(model)
        XCTAssertEqual(model.media, .ready(file))
        XCTAssertEqual(rig.seams.mediaRequests.map(\.authorAci), [StoriesFixture.sam])
        XCTAssertEqual(
            try StoryViewerPresenter.stageLabel(XCTUnwrap(model.current)), "Photo, \(StoriesFixture.photoCaption)"
        )
        await rig.advance(4999, model)
        XCTAssertEqual(model.index, 1)
        model.dismiss()
        XCTAssertEqual(rig.seams.releasedMedia, [file])
    }

    func testAFailedPhotoShowsTheFailureAndMovesOnAfterFiveSeconds() async throws {
        let rig = try XCTUnwrap(rig)
        rig.seams.mediaResult = .failure(.decrypt)
        let model = try await rig.viewer(at: "Sam Ito")
        model.next()
        await rig.settle(model)
        XCTAssertEqual(model.media, .failed(.decrypt))
        await rig.advance(4999, model)
        XCTAssertEqual(model.index, 1)
        await rig.advance(1, model)
        XCTAssertEqual(model.index, 2, "a failed story moves on after 5 s")
        XCTAssertTrue(rig.seams.releasedMedia.isEmpty, "nothing was decrypted, so nothing is released")
    }

    func testAVideosBarFillsOverTheVideosDuration() async throws {
        let rig = try XCTUnwrap(rig)
        let file = URL(fileURLWithPath: "/tmp/story-video.mp4")
        rig.seams.mediaResult = .success(file)
        let model = try await rig.viewer(at: "Sam Ito")
        model.next()
        model.next()
        await rig.settle(model)
        XCTAssertEqual(try StoryViewerPresenter.kind(of: XCTUnwrap(model.current)), .video)
        await rig.advance(6000, model)
        XCTAssertEqual(model.index, 2, "an unknown duration never borrows the 5 s of a photo")
        model.reportVideoDuration(milliseconds: 42000)
        model.reportVideoPlayback(rate: 1, isMuted: false)
        await rig.advance(21000, model)
        XCTAssertEqual(model.progress, 27000.0 / 42000.0, accuracy: 0.0001)
        XCTAssertEqual(model.videoPlayback, StoryViewerModel.VideoPlayback(rate: 1, isMuted: false))
        await rig.advance(15000, model)
        XCTAssertEqual(model.row?.name, "Mara Okafor", "the video's end opens the next row")
    }

    func testTheLinkChipHandsTheUnchangedURLOverOnlyOnceConfirmed() async throws {
        let rig = try XCTUnwrap(rig)
        let model = try await rig.viewer(at: "Sam Ito")
        let url = try XCTUnwrap(StoryViewerPresenter.link(XCTUnwrap(model.current)))
        model.setConfirmingLink(true)
        await rig.advance(6000, model)
        XCTAssertEqual(model.index, 0, "the story holds while Open <host>? is up")
        model.setConfirmingLink(false)
        XCTAssertTrue(rig.seams.openedLinks.isEmpty, "cancel hands nothing over")
        model.setConfirmingLink(true)
        model.openLink(url)
        XCTAssertEqual(rig.seams.openedLinks, [url])
        XCTAssertEqual(url.absoluteString, StoriesFixture.link)
    }

    /// MSGR-11.173-IOS: the story behind Open <host>? expires while the prompt is up, so the viewer moves on to the
    /// photo; confirming still opens exactly the URL the prompt named, never one re-read from the new story.
    func testConfirmingOpensThePromptedURLEvenAfterTheStoryMovedOn() async throws {
        let rig = try XCTUnwrap(rig)
        let model = try await rig.viewer(at: "Sam Ito")
        let shown = try XCTUnwrap(model.current)
        let prompted = try XCTUnwrap(StoryViewerPresenter.link(shown))
        model.setConfirmingLink(true)
        await rig.advance(shown.expiresAt - rig.clock.value, model)
        XCTAssertNotEqual(model.current?.timestamp, shown.timestamp, "the linked story expired under the prompt")
        XCTAssertNil(try StoryViewerPresenter.link(XCTUnwrap(model.current)))
        model.openLink(prompted)
        XCTAssertEqual(rig.seams.openedLinks, [prompted])
        XCTAssertFalse(model.isConfirmingLink)
    }

    /// The https-only rule lives in the model too: a URL that is not https with a host opens nothing.
    func testOpenLinkRefusesANonHTTPSURL() async throws {
        let rig = try XCTUnwrap(rig)
        let model = try await rig.viewer(at: "Sam Ito")
        for raw in ["http://example.org/rally", "tel:+15551234567", "msgr://link", "https:///nohost"] {
            model.setConfirmingLink(true)
            try model.openLink(XCTUnwrap(URL(string: raw)))
            XCTAssertFalse(model.isConfirmingLink, raw)
        }
        XCTAssertTrue(rig.seams.openedLinks.isEmpty, "no non-https URL reaches the browser seam")
    }
}
