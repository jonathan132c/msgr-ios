import XCTest

/// MSGR-31.10-IOS: the camera's conversation and Stories entries on the DEBUG scripted camera
/// (`-msgr-ui-test-camera fixture`). A conversation's Camera button opens the same camera, whose review has no Send to
/// sheet and a "Send" button, and Send lands back on that conversation; the Stories tab's New photo story opens it with
/// My story checked and "Send to 1", Send lands back on the Stories tab, and View once unchecks and greys My story and
/// disables Send until a chat is picked. A UI-test launch never sends over the network — the message and story counts
/// are CameraEntryWiringTests' job against the stubbed relay.
final class CameraEntryUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    // MARK: AC1: a conversation

    @MainActor
    func testAConversationsCameraReviewHasNoSheetAndSendReturnsToTheConversation() {
        let app = MsgrLaunch.app(arguments: [
            "-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "conversation",
            "-msgr-ui-test-camera", "fixture",
        ])
        let row = app.buttons["chat-row-mara-okafor"]
        XCTAssertTrue(row.waitForExistence(timeout: UIWait.standard), "Mara's chat row never appeared")
        row.tap()
        let camera = app.buttons["conversation-camera"]
        XCTAssertTrue(camera.waitForExistence(timeout: UIWait.standard), "the composer has no Camera button")
        XCTAssertEqual(camera.label, "Camera")
        XCTAssertGreaterThanOrEqual(camera.frame.height, 44 - 0.001, "Camera is shorter than 44 pt")

        camera.tap()
        takePhoto(in: app)

        let send = app.buttons["camera-send-button"]
        XCTAssertTrue(send.waitForExistence(timeout: UIWait.standard), "the review has no Send button")
        XCTAssertFalse(CameraUITests.element("camera-send-sheet", in: app).exists, "the review shows the Send to sheet")
        XCTAssertFalse(CameraUITests.element("camera-send-row-my-story", in: app).exists, "My story is offered")
        XCTAssertEqual(send.label, "Send")
        XCTAssertTrue(send.isEnabled)
        for option in ["camera-send-caption", "camera-send-once", "camera-send-hd"] {
            XCTAssertTrue(CameraUITests.element(option, in: app).exists, "the options row lost \(option)")
        }

        send.tap()

        XCTAssertTrue(
            app.buttons["conversation-camera"].waitForExistence(timeout: UIWait.standard),
            "Send did not return to the conversation"
        )
        XCTAssertTrue(
            CameraUITests.element("conversation-composer", in: app).exists, "Send did not land on the conversation"
        )
        XCTAssertFalse(app.buttons["camera-review-back"].exists, "the camera is still open")
    }

    // MARK: AC2: the Stories tab

    @MainActor
    func testNewPhotoStoryPreselectsMyStoryAndSendReturnsToTheStoriesTab() {
        let app = openStoriesCamera()
        let story = CameraUITests.element("camera-send-row-my-story", in: app)
        let send = app.buttons["camera-send-button"]

        XCTAssertTrue(story.isSelected, "My story is not checked")
        XCTAssertEqual(send.label, "Send to 1")
        XCTAssertTrue(send.isEnabled)

        send.tap()

        XCTAssertTrue(
            app.staticTexts["title-stories"].waitForExistence(timeout: UIWait.standard),
            "Send did not return to the Stories tab"
        )
        XCTAssertFalse(CameraUITests.element("camera-send-sheet", in: app).exists, "the review is still open")
    }

    // MARK: AC3: View once in the Stories entry

    @MainActor
    func testViewOnceUnchecksAndGreysMyStoryAndDisablesSendUntilAChatIsPicked() {
        let app = openStoriesCamera()
        let story = CameraUITests.element("camera-send-row-my-story", in: app)
        let send = app.buttons["camera-send-button"]
        let once = CameraUITests.element("camera-send-once", in: app)
        XCTAssertTrue(story.isSelected)

        once.tap()

        XCTAssertFalse(story.isSelected, "My story still reads checked under View once")
        XCTAssertFalse(story.isEnabled, "My story is not greyed out under View once")
        XCTAssertEqual(story.value as? String, "Not available for view-once")
        XCTAssertFalse(send.isEnabled, "Send is enabled with nobody to send to")
        XCTAssertEqual(send.label, "Choose who to send to")
        story.tap()
        XCTAssertFalse(story.isSelected, "a tap picked My story under View once")
        XCTAssertFalse(send.isEnabled)

        let chat = CameraUITests.element("camera-send-row-0", in: app)
        XCTAssertTrue(chat.waitForExistence(timeout: UIWait.standard), "the Stories camera lists no chat")
        chat.tap()

        XCTAssertTrue(send.isEnabled, "picking a chat did not enable Send")
        XCTAssertEqual(send.label, "Send to 1")
    }

    @MainActor
    func testBothTabsOfferCameraAndPhotosAndUseTheSamePhotoComposer() {
        let app = StoryComposerScreen.openStoriesTab()
        for (tab, trigger, title) in [
            ("tab-stories", "New photo story", "title-stories"),
            ("tab-chats", "chats-camera", "title-chats"),
        ] {
            app.tabBars.buttons[tab].tap()
            let button = app.buttons[trigger]
            XCTAssertTrue(button.waitForExistence(timeout: UIWait.standard))
            button.tap()

            let camera = CameraUITests.element("media-source-camera", in: app)
            let photos = CameraUITests.element("media-source-photos", in: app)
            XCTAssertTrue(camera.waitForExistence(timeout: UIWait.standard))
            XCTAssertTrue(photos.exists)
            photos.tap()
            expectPhotoComposer(in: app)
            app.buttons["story-composer-cancel"].tap()
            XCTAssertTrue(app.staticTexts[title].waitForExistence(timeout: UIWait.standard))

            button.tap()
            XCTAssertTrue(camera.waitForExistence(timeout: UIWait.standard))
            camera.tap()
            let picker = app.buttons["camera-picker"]
            XCTAssertTrue(picker.waitForExistence(timeout: UIWait.standard))
            picker.tap()
            expectPhotoComposer(in: app)
            app.buttons["story-composer-cancel"].tap()
            XCTAssertTrue(app.staticTexts[title].waitForExistence(timeout: UIWait.standard))
        }
    }

    @MainActor
    private func expectPhotoComposer(in app: XCUIApplication) {
        let photo = app.buttons["story-composer-tab-photo"]
        XCTAssertTrue(photo.waitForExistence(timeout: UIWait.standard))
        XCTAssertTrue(photo.isSelected)
        XCTAssertTrue(CameraUITests.element("story-composer-pick", in: app).exists)
        XCTAssertTrue(app.buttons["story-composer-post"].exists)
        XCTAssertFalse(app.buttons["camera-picker"].exists)
    }

    // MARK: Helpers

    /// The Stories tab, New photo story, then a photo: waits for the Send to sheet.
    @MainActor
    private func openStoriesCamera() -> XCUIApplication {
        let app = StoryComposerScreen.openStoriesTab()
        let button = app.buttons["New photo story"]
        XCTAssertTrue(button.waitForExistence(timeout: UIWait.standard))
        button.tap()
        CameraUITests.chooseCamera(in: app)
        takePhoto(in: app)
        XCTAssertTrue(
            CameraUITests.element("camera-send-sheet", in: app).waitForExistence(timeout: UIWait.standard),
            "the Stories camera's review has no Send to sheet"
        )
        return app
    }

    /// Waits for the camera, then taps the shutter.
    @MainActor
    private func takePhoto(in app: XCUIApplication) {
        let shutter = app.buttons["camera-shutter"]
        XCTAssertTrue(shutter.waitForExistence(timeout: UIWait.standard), "the camera did not open")
        shutter.tap()
        XCTAssertTrue(
            app.buttons["camera-review-back"].waitForExistence(timeout: UIWait.standard), "the shutter opened no review"
        )
    }
}
