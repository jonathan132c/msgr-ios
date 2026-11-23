import MsgrCore
@testable import MsgrStoriesFeature
import XCTest

/// MSGR-23.9-IOS: the Photo / Video tabs' rules off the simulator — Post with media and blank text, the 30 s video rule
/// (31 s refused with the exact copy, exactly 30 s accepted), the 200-character caption, the muted preview, Cancel
/// asking with media picked, and Discard / a post releasing the media (a video's temporary file deleted).
@MainActor
final class StoryComposerModelMediaTests: XCTestCase {
    private final class Relay: @unchecked Sendable {
        private let lock = NSLock()
        private var posts: [StoryComposePayload] = []
        var failing = false

        var recorded: [StoryComposePayload] {
            lock.withLock { posts }
        }

        var seams: StoryComposeSeams {
            StoryComposeSeams(post: { [self] payload in
                let fail = lock.withLock { () -> Bool in
                    posts.append(payload)
                    return failing
                }
                if fail {
                    throw StoryPostFailure.unavailable
                }
            })
        }
    }

    private var closes = 0
    private var cleanup: [URL] = []

    override func tearDown() {
        for url in cleanup {
            try? FileManager.default.removeItem(at: url)
        }
        super.tearDown()
    }

    private func model(_ relay: Relay = Relay(), tab: StoryComposerTab = .photo) -> StoryComposerModel {
        StoryComposerModel(seams: relay.seams, initialTab: tab) { [weak self] in self?.closes += 1 }
    }

    private let photo = StoryMedia(kind: .photo, content: .data(Data([0xFF, 0xD8, 0xFF])), contentType: "image/jpeg")

    private func video(milliseconds: Int64?) throws -> StoryMedia {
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

    // MARK: - Post's gate

    func testCanPostIsTrueWithPickedMediaAndBlankText() {
        let model = model()
        XCTAssertFalse(model.canPost, "blank text and no media")
        XCTAssertTrue(model.pick(photo))
        model.photoDecoded(photo)
        XCTAssertEqual(model.text, "")
        XCTAssertTrue(model.canPost, "media picked and drawn, text blank")
    }

    func testTheTextTabStillNeedsText() {
        let model = model(tab: .text)
        XCTAssertFalse(model.canPost)
        model.updateText("Hi")
        XCTAssertTrue(model.canPost)
    }

    func testAMediaPostCarriesTheMediaAndCaptionNotTheText() async {
        let relay = Relay()
        let model = model(relay)
        model.pick(photo)
        model.photoDecoded(photo)
        model.updateCaption("  Moving day  ")
        await model.post()
        XCTAssertEqual(relay.recorded.count, 1)
        XCTAssertEqual(relay.recorded.first?.media, photo)
        XCTAssertEqual(relay.recorded.first?.caption, "Moving day")
        XCTAssertEqual(relay.recorded.first?.audience, .myStory)
        XCTAssertEqual(closes, 1)
        XCTAssertNil(model.pickedMedia, "a successful post releases the media")
    }

    func testABlankCaptionIsNotSent() async {
        let relay = Relay()
        let model = model(relay)
        model.pick(photo)
        model.photoDecoded(photo)
        model.updateCaption("   ")
        await model.post()
        XCTAssertNil(relay.recorded.first?.caption)
    }

    func testAFailedMediaPostKeepsTheMediaAndCaption() async {
        let relay = Relay()
        relay.failing = true
        let model = model(relay)
        model.pick(photo)
        model.photoDecoded(photo)
        model.updateCaption("Moving day")
        await model.post()
        XCTAssertTrue(model.postFailed)
        XCTAssertEqual(model.pickedMedia, photo)
        XCTAssertEqual(model.caption, "Moving day")
        XCTAssertEqual(closes, 0)
    }

    // MARK: - The 30 s video rule

    func testAThirtyOneSecondVideoIsRefusedWithTheExactCopy() throws {
        let model = model(tab: .video)
        let long = try video(milliseconds: 31000)
        XCTAssertFalse(model.pick(long))
        XCTAssertEqual(model.mediaError, "Videos can be up to 30 seconds")
        XCTAssertNil(model.pickedMedia)
        XCTAssertFalse(model.canPost)
        XCTAssertFalse(fileExists(long), "the refused video's temporary copy is deleted")
    }

    func testAVideoJustOverThirtySecondsIsRefused() throws {
        let model = model(tab: .video)
        XCTAssertFalse(try model.pick(video(milliseconds: 30001)))
        XCTAssertEqual(model.mediaError, StoryComposerPresenter.videoTooLong)
    }

    func testAThirtySecondVideoIsAccepted() throws {
        let model = model(tab: .video)
        let exact = try video(milliseconds: 30000)
        XCTAssertTrue(model.pick(exact))
        XCTAssertNil(model.mediaError)
        XCTAssertEqual(model.pickedMedia, exact)
        XCTAssertEqual(model.tab, .video)
        XCTAssertTrue(model.canPost)
    }

    func testAVideoWithoutALengthIsRefused() throws {
        let model = model(tab: .video)
        XCTAssertFalse(try model.pick(video(milliseconds: nil)))
        XCTAssertEqual(model.mediaError, "Videos can be up to 30 seconds")
    }

    func testAnAcceptedPickClearsTheVideoError() throws {
        let model = model(tab: .video)
        try model.pick(video(milliseconds: 31000))
        try model.pick(video(milliseconds: 5000))
        XCTAssertNil(model.mediaError)
    }

    func testVideoLengthsRoundToMilliseconds() {
        XCTAssertEqual(StoryComposerModel.milliseconds(seconds: 30), 30000)
        XCTAssertEqual(StoryComposerModel.milliseconds(seconds: 30.0004), 30000)
        XCTAssertEqual(StoryComposerModel.milliseconds(seconds: 31), 31000)
        XCTAssertNil(StoryComposerModel.milliseconds(seconds: .nan))
        XCTAssertNil(StoryComposerModel.milliseconds(seconds: .infinity))
        XCTAssertNil(StoryComposerModel.milliseconds(seconds: -1))
    }

    // MARK: - Caption, preview

    func testTheCaptionIsCappedAtTwoHundredCharacters() {
        let model = model()
        let kept = model.updateCaption(String(repeating: "a", count: 201))
        XCTAssertEqual(kept.count, 200)
        XCTAssertEqual(model.caption.count, StoryRules.maxCaptionLength)
        XCTAssertEqual(StoryRules.maxCaptionLength, 200)
    }

    func testAVideoPreviewIsMuted() throws {
        let model = model(tab: .video)
        try model.pick(video(milliseconds: 12000))
        XCTAssertTrue(model.isPreviewMuted)
    }

    // MARK: - Tabs

    func testItOpensOnTheTabItWasGiven() {
        XCTAssertEqual(model(tab: .photo).tab, .photo)
        XCTAssertEqual(StoryComposerModel(seams: .unavailable).tab, .text)
    }

    func testSwitchingToAnotherKindsTabReleasesTheMedia() {
        let model = model()
        model.pick(photo)
        model.updateCaption("Hi")
        model.selectTab(.video)
        XCTAssertNil(model.pickedMedia)
        XCTAssertEqual(model.caption, "")
        XCTAssertEqual(model.tab, .video)
    }

    func testPickingAVideoFromThePhotoTabMovesToVideo() throws {
        let model = model()
        try model.pick(video(milliseconds: 1000))
        XCTAssertEqual(model.tab, .video)
    }

    // MARK: - Cancel / Discard

    func testCancelWithPickedMediaAsksDiscard() {
        let model = model()
        model.pick(photo)
        model.requestCancel()
        XCTAssertTrue(model.isConfirmingDiscard)
        XCTAssertEqual(closes, 0)
    }

    func testCancelWithNothingPickedClosesAtOnce() {
        let model = model()
        model.requestCancel()
        XCTAssertFalse(model.isConfirmingDiscard)
        XCTAssertEqual(closes, 1)
    }

    func testKeepEditingKeepsTheMedia() {
        let model = model()
        model.pick(photo)
        model.requestCancel()
        model.keepEditing()
        XCTAssertEqual(model.pickedMedia, photo)
        XCTAssertEqual(closes, 0)
    }

    func testDiscardReleasesTheMediaAndDeletesAVideosFile() throws {
        let model = model(tab: .video)
        let clip = try video(milliseconds: 12000)
        model.pick(clip)
        model.updateCaption("Hi")
        model.requestCancel()
        model.discard()
        XCTAssertNil(model.pickedMedia)
        XCTAssertEqual(model.caption, "")
        XCTAssertFalse(fileExists(clip))
        XCTAssertEqual(closes, 1)
    }

    // MARK: - The Stories tab entry

    func testNewPhotoStoryOpensTheComposerOnPhoto() {
        let stories = StoriesModel(makeStore: { throw StoryPostFailure.unavailable })
        stories.openComposer(on: .photo)
        XCTAssertEqual(stories.composer?.tab, .photo)
        stories.closeComposer()
        stories.openComposer()
        XCTAssertEqual(stories.composer?.tab, .text)
    }

    func testPickWithoutAFixtureOpensThePicker() throws {
        let stories = StoriesModel(makeStore: { throw StoryPostFailure.unavailable })
        stories.openComposer(on: .photo)
        let composer = try XCTUnwrap(stories.composer)
        composer.beginPicking()
        XCTAssertTrue(composer.isPickingMedia)
        XCTAssertNil(composer.pickedMedia)
    }

    /// The DEBUG UI-test stand-in: the pick button picks the fixture instead of presenting the system picker.
    func testAUITestMediaSourcePicksInsteadOfPresentingThePicker() throws {
        let stories = StoriesModel(makeStore: { throw StoryPostFailure.unavailable })
        let photo = photo
        stories.composerMediaSource = { _ in photo }
        stories.openComposer(on: .photo)
        let composer = try XCTUnwrap(stories.composer)
        composer.beginPicking()
        XCTAssertFalse(composer.isPickingMedia)
        XCTAssertEqual(composer.pickedMedia, photo)
    }

    func testTheTextTabNeverOpensThePicker() {
        let model = model(tab: .text)
        model.beginPicking()
        XCTAssertFalse(model.isPickingMedia)
    }
}
