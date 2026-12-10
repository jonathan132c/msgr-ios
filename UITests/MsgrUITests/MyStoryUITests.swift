import XCTest

/// MSGR-23.17-IOS: the My story card over the Stories fixture, driven through the production composer (posts recorded
/// by the DEBUG `UITestStoryPosts`, then stored by the same `OwnStoryRecorder` a real post uses) and the production
/// viewer. Before any post: plus badge, no ring, the card opens the composer. After a post: the image previews the most
/// recent story inside a ring, the plus is gone, the image plays your stories oldest first, and the rest of the card
/// still opens the composer. The story clock passing 24 h (a timer, never a delete) restores the plus. Every wait
/// returns as soon as its condition holds.
final class MyStoryUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    // MARK: - AC1 + AC2

    @MainActor
    func testPostedStoryShowsPreviewRingAndNoPlus() {
        let app = StoryComposerScreen.openStoriesTab()
        let card = MyStoryCardScreen(app: app)

        // AC2, before any story is posted: the plus at the image's bottom-left, no ring, the card opens the composer.
        card.expectInactive()
        app.buttons["stories-my-card"].tap()
        let composer = StoryComposerScreen(app: app)
        composer.expectInventory()
        composer.type("First story")
        composer.post.tap()
        composer.expectClosed()

        // AC1: the preview of the story just posted, inside the ring, and no plus.
        card.expectActive(preview: "First story")
    }

    // MARK: - AC3

    @MainActor
    func testTwoStoriesPlayInRecipientOrder() {
        let app = StoryComposerScreen.openStoriesTab()
        let card = MyStoryCardScreen(app: app)
        card.post("First story")
        card.post("Second story")
        card.expectActive(preview: "Second story")

        card.image.tap()

        let viewer = StoryViewerScreen(app: app)
        viewer.expectName("My story")
        viewer.expectStageLabel("First story")
        XCTAssertFalse(viewer.replyField.exists, "no reply bar on your own story")
        viewer.tapStage(atX: 0.8)
        viewer.expectStageLabel("Second story")
    }

    @MainActor
    func testPostedPhotoRendersInMyStory() {
        let app = StoryComposerScreen.openStoriesTab(
            media: "photo", arguments: ["-msgr-ui-test-stories-screenshots-off"]
        )
        let composer = StoryComposerScreen.openPhotoComposer(in: app)
        let pick = composer.element("story-composer-pick")
        XCTAssertTrue(pick.waitForExistence(timeout: UIWait.standard))
        pick.tap()
        composer.expectValue(composer.element("story-composer-photo"), "shown")
        composer.expectEnabled(composer.post)
        composer.post.tap()
        composer.expectClosed()

        let card = MyStoryCardScreen(app: app)
        card.expectActive(preview: "Photo")
        card.image.tap()
        let viewer = StoryViewerScreen(app: app)
        viewer.expectName("My story")
        viewer.expectStageLabel("Photo")

        let frame = app.windows.firstMatch.frame
        let photoRendered = NSPredicate { _, _ in
            guard let screen = CallScreenshot(XCUIScreen.main.screenshot().image),
                  let left = screen.pixel(at: CGPoint(x: frame.width * 0.25, y: frame.height * 0.48)),
                  let right = screen.pixel(at: CGPoint(x: frame.width * 0.75, y: frame.height * 0.48))
            else { return false }
            // The fixture's red channel rises left to right while green stays at 60%.
            return left[1] > 100 && right[1] > 100 && Int(right[0]) - Int(left[0]) > 80
        }
        let drawn = XCTNSPredicateExpectation(predicate: photoRendered, object: nil)
        wait(for: [drawn], timeout: UIWait.standard)
        let receipt = XCTAttachment(screenshot: app.screenshot())
        receipt.name = "Posted photo playing in My story"
        receipt.lifetime = .keepAlways
        add(receipt)
    }

    // MARK: - AC4

    @MainActor
    func testCardTapOutsideImageOpensComposerWhileStoryActive() {
        let app = StoryComposerScreen.openStoriesTab()
        let card = MyStoryCardScreen(app: app)
        card.post("First story")
        card.expectActive(preview: "First story")

        let cardFrame = app.buttons["stories-my-card"].frame
        let imageFrame = card.image.frame
        XCTAssertGreaterThanOrEqual(imageFrame.width, 44, "the image is a 44 pt target")
        XCTAssertGreaterThanOrEqual(imageFrame.height, 44, "the image is a 44 pt target")
        let tapX = imageFrame.maxX + (cardFrame.maxX - imageFrame.maxX) / 2
        XCTAssertFalse(imageFrame.contains(CGPoint(x: tapX, y: cardFrame.midY)), "the tap lands outside the image")
        app.windows.firstMatch.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: tapX, dy: cardFrame.midY)).tap()

        let composer = StoryComposerScreen(app: app)
        XCTAssertTrue(composer.post.waitForExistence(timeout: UIWait.standard), "the composer opened")
        XCTAssertFalse(StoryViewerScreen(app: app).element("story-viewer-name").exists, "the viewer opened instead")
    }

    // MARK: - AC2: expiry restores the plus

    @MainActor
    func testExpiryRestoresThePlusAndDropsTheRing() {
        let app = StoryComposerScreen.openStoriesTab()
        let card = MyStoryCardScreen(app: app)
        card.post("First story")
        card.expectActive(preview: "First story")

        card.image.tap()
        let viewer = StoryViewerScreen(app: app)
        viewer.expectStageLabel("First story")
        // The ONE story clock moves 24 h: the story expires on the timer — nothing deletes it.
        viewer.step(86_400_000)
        viewer.expectDismissed()

        card.expectInactive()
    }
}

/// The My story card's image, preview, ring and plus badge.
@MainActor
struct MyStoryCardScreen {
    let app: XCUIApplication

    var image: XCUIElement {
        element("stories-my-image")
    }

    var plus: XCUIElement {
        app.images["stories-my-plus"]
    }

    func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    /// New text story › types `body` › Post, back on the Stories tab.
    func post(_ body: String) {
        let button = app.buttons["New text story"]
        XCTAssertTrue(button.waitForExistence(timeout: UIWait.standard))
        button.tap()
        let composer = StoryComposerScreen(app: app)
        XCTAssertTrue(composer.post.waitForExistence(timeout: UIWait.standard))
        composer.type(body)
        composer.post.tap()
        composer.expectClosed()
    }

    func expectInactive() {
        XCTAssertTrue(plus.waitForExistence(timeout: UIWait.standard), "the plus badge is missing")
        let image = image
        expect("the image reads no active story") { image.exists && image.value as? String == "no active story" }
        // AC2: the plus sits at the image's bottom-left corner.
        let plusFrame = plus.frame
        let imageFrame = image.frame
        XCTAssertLessThan(plusFrame.midX, imageFrame.midX, "the plus badge is not on the image's left")
        XCTAssertGreaterThan(plusFrame.midY, imageFrame.midY, "the plus badge is not at the image's bottom")
        XCTAssertLessThanOrEqual(plusFrame.minX, imageFrame.minX, "the plus badge misses the left edge")
        XCTAssertGreaterThanOrEqual(plusFrame.maxY, imageFrame.maxY, "the plus badge misses the bottom edge")
        XCTAssertFalse(element("stories-my-ring").exists, "a ring is drawn with no active story")
        XCTAssertFalse(element("stories-my-preview").exists)
    }

    func expectActive(preview: String) {
        let shown = element("stories-my-preview")
        expect("the preview reads \(preview)") { shown.exists && shown.label == preview }
        XCTAssertTrue(element("stories-my-ring").exists, "no ring around the active story")
        XCTAssertTrue(plus.waitForNonExistence(timeout: UIWait.standard), "the plus badge is still shown")
        // The image is its own tap target, a container holding the preview and the ring (so XCUITest reports it as
        // a container, not a button); a tap on it plays your stories (testTwoStoriesPlayInRecipientOrder).
        XCTAssertTrue(image.exists && image.isHittable, "the image is not its own tap target")
    }

    func expect(_ name: String, _ condition: @escaping () -> Bool) {
        let waiter = XCTWaiter().wait(
            for: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in condition() }, object: nil)],
            timeout: UIWait.standard
        )
        XCTAssertEqual(waiter, .completed, name)
    }
}
