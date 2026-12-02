import XCTest

/// MSGR-23.9-IOS: photo and video stories over the Stories fixture. The system PhotosPicker runs out of process and
/// cannot be driven, so `-msgr-ui-test-story-media photo|video|video-30|video-too-long` makes the composer's pick
/// button pick fixture media instead (`UITestStoryPickedMedia`); posting goes through the DEBUG `UITestStoryPosts`
/// recorder. Every wait returns as soon as its condition holds.
final class StoryComposerMediaUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    /// The Stories tab, then New photo story.
    @MainActor
    private func openPhotoComposer(media: String? = nil) -> StoryComposerScreen {
        let app = StoryComposerScreen.openStoriesTab(media: media)
        let button = app.buttons["New photo story"]
        XCTAssertTrue(button.waitForExistence(timeout: UIWait.standard))
        XCTAssertTrue(button.isEnabled, "New photo story is enabled")
        button.tap()
        let screen = StoryComposerScreen(app: app)
        XCTAssertTrue(screen.post.waitForExistence(timeout: UIWait.standard))
        return screen
    }

    @MainActor
    private func pick(_ screen: StoryComposerScreen) {
        let pick = screen.element("story-composer-pick")
        XCTAssertTrue(pick.waitForExistence(timeout: UIWait.standard))
        pick.tap()
    }

    // MARK: - AC4

    @MainActor
    func testNewPhotoStoryOpensTheComposerFullScreenOnThePhotoSegment() {
        let screen = openPhotoComposer()
        let app = screen.app
        let photo = app.buttons["story-composer-tab-photo"]
        XCTAssertTrue(photo.waitForExistence(timeout: UIWait.standard))
        screen.expect("the Photo segment is selected") { photo.isSelected }
        XCTAssertFalse(app.buttons["story-composer-tab-text"].isSelected)
        XCTAssertFalse(app.buttons["story-composer-tab-video"].isSelected)
        XCTAssertTrue(screen.cancel.isHittable)
        XCTAssertFalse(screen.field.exists, "the Text canvas is not shown on Photo")

        // Full screen: the cover spans the window and the Stories tab chrome underneath is not reachable.
        let window = app.windows.firstMatch.frame
        XCTAssertLessThan(screen.cancel.frame.minY, window.height * 0.15, "Cancel sits at the top of the window")
        XCTAssertGreaterThan(screen.post.frame.maxY, window.height * 0.85, "Post sits at the bottom of the window")
        let storiesTab = app.tabBars.buttons["tab-stories"]
        XCTAssertFalse(storiesTab.exists && storiesTab.isHittable, "the tab bar shows through the composer")
    }

    // MARK: - AC3

    @MainActor
    func testPostIsEnabledOnceAPhotoIsPickedWithBlankText() {
        let screen = openPhotoComposer(media: "photo")
        XCTAssertFalse(screen.post.isEnabled, "nothing picked, text blank")

        pick(screen)

        let photo = screen.element("story-composer-photo")
        XCTAssertTrue(photo.waitForExistence(timeout: UIWait.standard))
        screen.expectEnabled(screen.post)
        XCTAssertFalse(screen.field.exists, "no story text was typed")

        // Once the photo is drawn, filling the canvas never widens the sheet past the window.
        screen.expectValue(photo, "shown")
        let window = screen.app.windows.firstMatch.frame
        XCTAssertGreaterThanOrEqual(screen.cancel.frame.minX, window.minX, "Cancel was pushed off screen")
        XCTAssertLessThanOrEqual(screen.post.frame.maxX, window.maxX, "Post was pushed off screen")
        XCTAssertTrue(screen.cancel.isHittable, "Cancel is reachable with the photo drawn")
    }

    @MainActor
    func testATwoHundredAndOneCharacterCaptionHoldsTwoHundred() {
        let screen = openPhotoComposer(media: "photo")
        pick(screen)
        let caption = screen.element("story-composer-caption")
        XCTAssertTrue(caption.waitForExistence(timeout: UIWait.standard))

        focusCaption(caption, in: screen)
        caption.typeText(String(repeating: "a", count: 201))

        screen.expect("the caption holds 200 characters") { (caption.value as? String)?.count == 200 }
        XCTAssertEqual((caption.value as? String)?.count, 200)
    }

    @MainActor
    func testAPickedVideoIsPreviewedMuted() {
        let screen = openPhotoComposer(media: "video")
        pick(screen)

        let preview = screen.element("story-composer-video-preview")
        XCTAssertTrue(preview.waitForExistence(timeout: UIWait.standard))
        screen.expectValue(preview, "muted")
        screen.expect("the Video segment is selected") { screen.app.buttons["story-composer-tab-video"].isSelected }
        screen.expectEnabled(screen.post)
    }

    @MainActor
    func testCancelWithPickedMediaAsksDiscardThisStory() {
        let screen = openPhotoComposer(media: "photo")
        pick(screen)
        screen.expectEnabled(screen.post)

        screen.cancel.tap()
        let dialog = screen.app.alerts["Discard this story?"]
        XCTAssertTrue(dialog.waitForExistence(timeout: UIWait.standard))
        XCTAssertTrue(dialog.staticTexts["Discard this story?"].exists)
        XCTAssertTrue(dialog.buttons["Discard"].firstMatch.exists)
        XCTAssertTrue(dialog.buttons["Keep editing"].firstMatch.exists)

        dialog.buttons["Keep editing"].firstMatch.tap()
        XCTAssertTrue(dialog.waitForNonExistence(timeout: UIWait.standard))
        XCTAssertTrue(screen.element("story-composer-photo").exists, "the photo is kept")

        screen.cancel.tap()
        XCTAssertTrue(dialog.waitForExistence(timeout: UIWait.standard))
        dialog.buttons["Discard"].firstMatch.tap()
        screen.expectClosed()
        screen.expectLabel(screen.element("stories-probe-posted"), "none")
    }

    // MARK: - AC1 (the composer's half of the video rule)

    @MainActor
    func testAThirtyOneSecondVideoShowsTheLimitAndCannotBePosted() {
        let screen = openPhotoComposer(media: "video-too-long")
        pick(screen)

        screen.expectLabel(screen.element("story-composer-media-error"), "Videos can be up to 30 seconds")
        XCTAssertFalse(screen.post.isEnabled)
        XCTAssertFalse(screen.element("story-composer-video-preview").exists)
    }

    @MainActor
    func testAThirtySecondVideoIsAccepted() {
        let screen = openPhotoComposer(media: "video-30")
        pick(screen)

        XCTAssertTrue(screen.element("story-composer-video-preview").waitForExistence(timeout: UIWait.standard))
        screen.expectEnabled(screen.post)
        XCTAssertFalse(screen.element("story-composer-media-error").exists)
    }

    // MARK: - Post

    @MainActor
    func testAPhotoPostCarriesTheMediaAndCaptionAndCloses() {
        let screen = openPhotoComposer(media: "photo")
        pick(screen)
        let caption = screen.element("story-composer-caption")
        XCTAssertTrue(caption.waitForExistence(timeout: UIWait.standard))
        focusCaption(caption, in: screen)
        caption.typeText("Moving day")
        // MSGR-11.178-IOS: Post opens only once the photo is drawn — wait on that state, never tap a disabled Post.
        screen.expectValue(screen.element("story-composer-photo"), "shown")
        screen.expectEnabled(screen.post)

        screen.post.tap()

        screen.expectClosed()
        screen.expectLabel(screen.element("stories-probe-posted"), "photo|image/jpeg|none|Moving day|my-story")
    }

    /// Taps the caption with a real touch at its centre. On iOS 26.2 XCUITest's hittability check resolves the
    /// caption's centre to the picked photo underneath (`isHittable` is false although a touch there focuses the
    /// field), so `caption.tap()` refuses before touching. The keyboard proves the field took focus.
    @MainActor
    private func focusCaption(_ caption: XCUIElement, in screen: StoryComposerScreen) {
        caption.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(
            screen.app.keyboards.firstMatch.waitForExistence(timeout: UIWait.standard), "the caption took no focus"
        )
    }
}
