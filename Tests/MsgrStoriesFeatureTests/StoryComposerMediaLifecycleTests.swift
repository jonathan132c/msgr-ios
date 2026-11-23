import MsgrCore
@testable import MsgrStoriesFeature
import XCTest

/// MSGR-23.9-IOS: the picked media's lifecycle around the composer — no plaintext video copy outlives the compose
/// (a dismissal from outside, a picker load landing late, a pick refused mid-post, a post failing after a dismissal) —
/// and the picker's feedback (loading progress, a failed load, a long video refused before its copy, a photo the
/// bounded decoder cannot draw dropped so Post cannot send it unseen).
@MainActor
final class StoryComposerMediaLifecycleTests: XCTestCase {
    private var cleanup: [URL] = []

    override func tearDown() {
        for url in cleanup {
            try? FileManager.default.removeItem(at: url)
        }
        super.tearDown()
    }

    private func model(tab: StoryComposerTab = .photo) -> StoryComposerModel {
        StoryComposerModel(seams: .unavailable, initialTab: tab)
    }

    private func stories(_ seams: StoryComposeSeams = .unavailable) -> StoriesModel {
        StoriesModel(makeStore: { throw StoryPostFailure.unavailable }, composerSeams: seams)
    }

    private let photo = StoryMedia(kind: .photo, content: .data(Data([0xFF, 0xD8, 0xFF])), contentType: "image/jpeg")

    private func video(milliseconds: Int64) throws -> StoryMedia {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("story-\(UUID().uuidString).mov")
        try Data([1, 2, 3]).write(to: url)
        cleanup.append(url)
        return StoryMedia(
            kind: .video, content: .file(url), contentType: "video/quicktime", durationMilliseconds: milliseconds
        )
    }

    private func fileExists(_ media: StoryMedia) -> Bool {
        guard case let .file(url) = media.content else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    // MARK: - No plaintext copy outlives the compose

    func testClosingTheComposerFromOutsideDeletesThePickedVideo() throws {
        let stories = stories()
        stories.openComposer(on: .video)
        let composer = try XCTUnwrap(stories.composer)
        let clip = try video(milliseconds: 12000)
        XCTAssertTrue(composer.pick(clip))

        stories.closeComposer()

        XCTAssertNil(stories.composer)
        XCTAssertNil(composer.pickedMedia)
        XCTAssertFalse(fileExists(clip), "the cover's dismissal left the video's temporary copy")
    }

    func testAPickThatLandsAfterTheComposerClosedIsRefusedAndDeleted() throws {
        let stories = stories()
        stories.openComposer(on: .video)
        let composer = try XCTUnwrap(stories.composer)
        stories.closeComposer()
        let late = try video(milliseconds: 12000)

        XCTAssertFalse(composer.pick(late))

        XCTAssertNil(composer.pickedMedia)
        XCTAssertFalse(fileExists(late), "a late picker load left its temporary copy")
    }

    func testAPickRefusedWhilePostingDeletesTheIncomingFile() async throws {
        let gate = StoryComposePostGate()
        let model = StoryComposerModel(seams: gate.seams, initialTab: .video)
        let posted = try video(milliseconds: 12000)
        model.pick(posted)
        let post = Task { await model.post() }
        await gate.waitUntilPosting()
        let incoming = try video(milliseconds: 5000)

        XCTAssertFalse(model.pick(incoming))
        XCTAssertFalse(fileExists(incoming), "the refused pick left its temporary copy")
        XCTAssertTrue(fileExists(posted), "the video being posted was deleted")

        gate.release()
        await post.value
        XCTAssertFalse(fileExists(posted), "a successful post releases the posted video")
    }

    func testDismissalDuringAPostReleasesTheMediaWhenThePostFails() async throws {
        let gate = StoryComposePostGate(failing: true)
        let stories = stories(gate.seams)
        stories.openComposer(on: .video)
        let composer = try XCTUnwrap(stories.composer)
        let clip = try video(milliseconds: 12000)
        composer.pick(clip)
        let post = Task { await composer.post() }
        await gate.waitUntilPosting()

        stories.closeComposer()
        XCTAssertTrue(fileExists(clip), "the post in flight still reads the video")

        gate.release()
        await post.value
        XCTAssertFalse(fileExists(clip), "a failed post after the dismissal left the video")
    }

    // MARK: - Picker feedback

    func testLoadingShowsProgressUntilThePickLands() {
        let model = model()
        model.beginLoadingMedia()
        XCTAssertTrue(model.isLoadingMedia)
        model.pick(photo)
        XCTAssertFalse(model.isLoadingMedia)
    }

    func testAFailedPickerLoadSaysSo() {
        let model = model()
        model.beginLoadingMedia()
        model.mediaLoadFailed()
        XCTAssertFalse(model.isLoadingMedia)
        XCTAssertEqual(model.mediaError, "Couldn't load that item. Try another.")
        XCTAssertNil(model.pickedMedia)
    }

    func testALongVideoRefusedBeforeItsCopyShowsTheThirtySecondRule() {
        let model = model(tab: .video)
        model.beginLoadingMedia()
        model.refuseVideo()
        XCTAssertFalse(model.isLoadingMedia)
        XCTAssertEqual(model.mediaError, StoryComposerPresenter.videoTooLong)
        XCTAssertNil(model.pickedMedia)
        XCTAssertFalse(model.canPost)
    }

    func testAPhotoTheDecoderRefusesIsDroppedSoPostIsDisabled() {
        let model = model()
        model.pick(photo)
        XCTAssertFalse(model.canPost, "Post was tappable before the photo was decoded (MSGR-11.178-IOS)")
        model.photoUndecodable(photo)
        XCTAssertNil(model.pickedMedia)
        XCTAssertFalse(model.canPost, "Post stayed enabled for a photo the author cannot see")
        XCTAssertEqual(model.mediaError, "Couldn't show that photo. Try another.")
    }

    func testAnUndecodableReportForAReplacedPhotoChangesNothing() {
        let model = model()
        let other = StoryMedia(kind: .photo, content: .data(Data([0x89, 0x50])), contentType: "image/png")
        model.pick(photo)
        model.pick(other)
        model.photoUndecodable(photo)
        XCTAssertEqual(model.pickedMedia, other)
        XCTAssertNil(model.mediaError)
    }
}
