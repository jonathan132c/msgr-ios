import XCTest

/// MSGR-31.14-IOS: the review-and-send screen (design/msgr/CameraSend.dc.html) after a shutter tap on the DEBUG
/// scripted camera (`-msgr-ui-test-camera fixture`) over the seeded artboard chats. The review, model, sheet and the
/// shell's recipient seam are production; a UI-test launch never sends anything over the network.
final class CameraSendUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    /// Opens the camera, takes a capture and waits for the Send to sheet.
    @MainActor
    private static func review(extra: [String] = []) -> XCUIApplication {
        let app = CameraUITests.openCamera(fixture: "fixture", extra: extra)
        let shutter = app.buttons["camera-shutter"]
        XCTAssertTrue(shutter.waitForExistence(timeout: UIWait.standard))
        shutter.tap()
        XCTAssertTrue(
            CameraUITests.element("camera-send-sheet", in: app).waitForExistence(timeout: UIWait.standard),
            "the review-and-send screen did not replace the placeholder"
        )
        return app
    }

    // MARK: AC5: the review replaces the placeholder; Retake; the note; the local search

    @MainActor
    func testTheReviewShowsTheSheetAndRetakeReturnsToTheCameraWithoutADialog() {
        let app = Self.review()

        XCTAssertEqual(app.staticTexts["camera-send-title"].label, "Send to")
        XCTAssertEqual(app.staticTexts["camera-send-note"].label, "Location data is removed")
        XCTAssertEqual(CameraUITests.element("camera-review-image", in: app).value as? String, "30×40")
        let back = app.buttons["camera-review-back"]
        XCTAssertEqual(back.label, "Retake")

        back.tap()

        XCTAssertTrue(app.buttons["camera-shutter"].waitForExistence(timeout: UIWait.standard), "Retake did not return")
        XCTAssertFalse(app.staticTexts["Discard photo?"].exists, "Retake asked to discard")
        XCTAssertFalse(CameraUITests.element("camera-send-sheet", in: app).exists)
    }

    @MainActor
    func testSearchFiltersTheChatRowsLocally() {
        let app = Self.review()
        let rows = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'camera-send-row-'"))
        XCTAssertTrue(CameraUITests.element("camera-send-row-my-story", in: app).exists, "My story is not listed")
        let before = rows.count
        XCTAssertGreaterThan(before, 2, "the seeded chats are not listed")

        let search = app.textFields["camera-send-search"]
        search.tap()
        search.typeText("Mara")

        let mara = CameraUITests.element("camera-send-row-0", in: app)
        XCTAssertTrue(mara.waitForExistence(timeout: UIWait.standard))
        XCTAssertEqual(rows.count, 1, "the search did not filter the rows")
        XCTAssertEqual(mara.label, "Mara Okafor")
    }

    // MARK: AC1 / AC7: the Send button, checkbox rows

    @MainActor
    func testSendReadsChooseWhoUntilTwoChatsArePickedThenSendToTwo() {
        let app = Self.review()
        let send = app.buttons["camera-send-button"]
        XCTAssertEqual(send.label, "Choose who to send to")
        XCTAssertFalse(send.isEnabled, "Send is enabled with nobody picked")

        let first = CameraUITests.element("camera-send-row-0", in: app)
        let second = CameraUITests.element("camera-send-row-1", in: app)
        XCTAssertFalse(first.label.isEmpty, "a row has no name")
        XCTAssertFalse(first.isSelected)
        first.tap()
        second.tap()

        XCTAssertTrue(first.isSelected, "a checked row does not read checked")
        XCTAssertTrue(second.isSelected)
        XCTAssertEqual(send.label, "Send to 2")
        XCTAssertTrue(send.isEnabled)
        XCTAssertGreaterThanOrEqual(first.frame.height, 44 - 0.001, "a row is shorter than 44 pt")
    }

    // MARK: AC4: Close asks once; Discard closes; Send closes to the chat list

    @MainActor
    func testCloseAsksDiscardPhotoOnceAndDiscardClosesTheCamera() {
        let app = Self.review()

        app.buttons["camera-review-close"].tap()

        let title = app.staticTexts["Discard photo?"]
        XCTAssertTrue(title.waitForExistence(timeout: UIWait.standard), "Close did not ask to discard")
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label == 'Discard photo?'")).count, 1)
        app.buttons["Keep editing"].tap()
        XCTAssertTrue(CameraUITests.element("camera-send-sheet", in: app).waitForExistence(timeout: UIWait.standard))

        CameraUITests.swipeDown(on: CameraUITests.element("camera-review-image", in: app))
        XCTAssertTrue(title.waitForExistence(timeout: UIWait.standard), "a swipe down did not ask to discard")
        app.buttons["Discard"].tap()

        XCTAssertTrue(
            app.buttons["chats-camera"].waitForExistence(timeout: UIWait.standard), "Discard did not close the camera"
        )
    }

    @MainActor
    func testSendClosesToTheChatList() {
        let app = Self.review()
        CameraUITests.element("camera-send-row-0", in: app).tap()

        app.buttons["camera-send-button"].tap()

        XCTAssertTrue(
            app.buttons["chats-camera"].waitForExistence(timeout: UIWait.standard),
            "Send did not close to the chat list"
        )
    }

    // MARK: AC5: a clip plays muted in a loop and asks "Discard video?"

    @MainActor
    func testAClipPlaysMutedInALoopAndAsksDiscardVideo() {
        let app = Self.review(extra: ["-msgr-ui-test-camera-capture", "video"])

        let player = CameraUITests.element("camera-review-video", in: app)
        XCTAssertTrue(player.waitForExistence(timeout: UIWait.standard), "the clip has no player")
        XCTAssertEqual(player.value as? String, "muted, looping")
        app.buttons["camera-review-close"].tap()
        XCTAssertTrue(app.staticTexts["Discard video?"].waitForExistence(timeout: UIWait.standard))
    }

    // MARK: AC7: Dynamic Type scales the sheet text (a measured layout change, not mere presence)

    @MainActor
    func testTheLargestDynamicTypeSizeScalesTheSheetText() {
        let regular = Self.review()
        let regularTitle = regular.staticTexts["camera-send-title"].frame.height
        let regularRow = CameraUITests.element("camera-send-row-my-story", in: regular).frame.height
        regular.terminate()

        let large = Self.review(
            extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        )
        let largeTitle = large.staticTexts["camera-send-title"].frame.height
        let largeRow = CameraUITests.element("camera-send-row-my-story", in: large).frame.height

        XCTAssertGreaterThan(largeTitle, regularTitle, "the sheet title did not grow (\(regularTitle) → \(largeTitle))")
        XCTAssertGreaterThan(largeRow, regularRow, "the row text did not grow (\(regularRow) → \(largeRow))")
        XCTAssertGreaterThanOrEqual(largeRow, 44 - 0.001)
    }

    // MARK: MSGR-31.15-IOS: View once

    @MainActor
    func testViewOnceGreysOutMyStoryAndSwitchesTheNoteAndItsAccessibility() {
        let app = Self.review()
        // A toggle-trait button is not typed Button by XCUITest (as the checkbox rows), so look it up by identifier.
        let once = CameraUITests.element("camera-send-once", in: app)
        let note = app.staticTexts["camera-send-note"]
        let story = CameraUITests.element("camera-send-row-my-story", in: app)
        XCTAssertTrue(once.waitForExistence(timeout: UIWait.standard), "the View once option is missing")
        XCTAssertEqual(once.label, "View once off")
        XCTAssertFalse(once.isSelected)
        XCTAssertEqual(note.label, "Location data is removed")
        XCTAssertTrue(story.isEnabled)
        XCTAssertGreaterThanOrEqual(once.frame.height, 44 - 0.001, "View once is shorter than 44 pt")
        XCTAssertGreaterThanOrEqual(once.frame.width, 44 - 0.001, "View once is narrower than 44 pt")

        once.tap()

        XCTAssertEqual(once.label, "View once on")
        XCTAssertTrue(once.isSelected, "View once does not read selected while on")
        XCTAssertEqual(note.label, "View once: not available for stories")
        XCTAssertFalse(story.isEnabled, "My story can still be picked while View once is on")
        XCTAssertEqual(story.value as? String, "Not available for view-once")
        story.tap()
        XCTAssertFalse(story.isSelected, "a tap picked My story while View once is on")
        XCTAssertEqual(app.buttons["camera-send-button"].label, "Choose who to send to")

        once.tap()

        XCTAssertEqual(once.label, "View once off")
        XCTAssertEqual(note.label, "Location data is removed")
        XCTAssertTrue(story.isEnabled, "My story stayed greyed out after View once was turned off")
    }

    @MainActor
    func testAViewOnceSendClosesToTheChatList() {
        let app = Self.review()
        CameraUITests.element("camera-send-once", in: app).tap()
        CameraUITests.element("camera-send-row-0", in: app).tap()

        app.buttons["camera-send-button"].tap()

        XCTAssertTrue(
            app.buttons["chats-camera"].waitForExistence(timeout: UIWait.standard),
            "a view-once Send did not close to the chat list"
        )
    }

    // MARK: MSGR-31.6-IOS: HD (`-msgr-ui-test-camera-hd` scripts the launch config fetch; the rule is production)

    @MainActor
    func testHDStartsOnFromTheServerDefaultReadsHighQualityAndATapTurnsItOff() {
        let app = Self.review(extra: ["-msgr-ui-test-camera-hd", "on"])
        // A toggle-trait button is looked up by identifier, like View once.
        let hd = CameraUITests.element("camera-send-hd", in: app)
        XCTAssertTrue(hd.waitForExistence(timeout: UIWait.standard), "the HD option is missing")
        XCTAssertGreaterThanOrEqual(hd.frame.height, 44 - 0.001, "HD is shorter than 44 pt")
        XCTAssertGreaterThanOrEqual(hd.frame.width, 44 - 0.001, "HD is narrower than 44 pt")
        XCTAssertEqual(hd.label, "High quality on", "a true server default did not start HD on")
        XCTAssertTrue(hd.isSelected, "HD does not read selected while on")

        hd.tap()

        XCTAssertEqual(hd.label, "High quality off")
        XCTAssertFalse(hd.isSelected)
        let once = CameraUITests.element("camera-send-once", in: app)
        XCTAssertEqual(once.label, "View once off", "HD changed View once")
    }

    @MainActor
    func testACachedTrueDefaultStartsHDOnWhenTheLaunchFetchFails() {
        let app = Self.review(extra: ["-msgr-ui-test-camera-hd", "fail-cached-on"])
        let hd = CameraUITests.element("camera-send-hd", in: app)
        XCTAssertTrue(hd.waitForExistence(timeout: UIWait.standard), "the HD option is missing")

        XCTAssertEqual(hd.label, "High quality on", "a cached true with a failed fetch did not start HD on")
        XCTAssertTrue(hd.isSelected)
    }

    @MainActor
    func testWithTheFetchFailingAndNoCacheHDStartsOff() {
        let app = Self.review(extra: ["-msgr-ui-test-camera-hd", "fail-none"])
        let hd = CameraUITests.element("camera-send-hd", in: app)
        XCTAssertTrue(hd.waitForExistence(timeout: UIWait.standard), "the HD option is missing")

        XCTAssertEqual(hd.label, "High quality off")
        XCTAssertFalse(hd.isSelected)

        hd.tap()

        XCTAssertEqual(hd.label, "High quality on")
        XCTAssertTrue(hd.isSelected)
    }

    // MARK: MSGR-31.16-IOS: the edit toolbar's Crop and rotate

    /// AC4 (photo): a toggle labelled "Crop and rotate" whose pressed state flips, measured at least 44 × 44 pt, inside
    /// the Edit toolbar, which sits in the top row's right half, left of Close (measured layout, not mere presence).
    @MainActor
    func testCropAndRotateIsAPressedStateToggleOnTheToolbarTopRight() {
        let app = Self.review()
        // A toggle-trait button is looked up by identifier, like View once.
        let crop = CameraUITests.element("camera-edit-crop-rotate", in: app)
        XCTAssertTrue(crop.waitForExistence(timeout: UIWait.standard), "Crop and rotate is missing on a photo")
        XCTAssertEqual(crop.label, "Crop and rotate")
        XCTAssertFalse(crop.isSelected)
        XCTAssertGreaterThanOrEqual(crop.frame.width, 44 - 0.001, "Crop and rotate is narrower than 44 pt")
        XCTAssertGreaterThanOrEqual(crop.frame.height, 44 - 0.001, "Crop and rotate is shorter than 44 pt")

        let toolbar = CameraUITests.element("camera-edit-toolbar", in: app)
        let close = app.buttons["camera-review-close"]
        let screen = app.windows.firstMatch.frame
        XCTAssertTrue(toolbar.frame.insetBy(dx: -0.5, dy: -0.5).contains(crop.frame), "not on the Edit toolbar")
        // MSGR-31.18-IOS: the chip now holds Crop and rotate, Draw and Add text (the design's order), so Crop, its
        // first tool, may start left of the midline; the toolbar it sits in is what the artboard places on the right.
        // MSGR-11.260-IOS: `crop.frame.minX > screen.midX` is NOT restored, on purpose and not for want of a check: the
        // chip is 3 x 44 pt + 2 x 6 pt = 144 pt wide and ends left of the 44 pt Close, so on the 393 pt iPhone 15 the
        // leading edge of its first tool falls left of the midline whatever the design intends. What the artboard
        // fixes is checked on measured frames instead: the toolbar is on the right, Crop is its LEADING tool (Crop,
        // Draw, Add text in that order, no overlap) and the chip ends left of Close.
        XCTAssertGreaterThan(toolbar.frame.midX, screen.midX, "the Edit toolbar is not on the right")
        let draw = CameraUITests.element("camera-edit-draw", in: app)
        let addText = CameraUITests.element("camera-edit-add-text", in: app)
        XCTAssertTrue(draw.exists && addText.exists, "the toolbar lacks Draw or Add text")
        XCTAssertLessThanOrEqual(crop.frame.maxX, draw.frame.minX + 0.5, "Crop and rotate is not before Draw")
        XCTAssertLessThanOrEqual(draw.frame.maxX, addText.frame.minX + 0.5, "Draw is not before Add text")
        XCTAssertLessThanOrEqual(addText.frame.maxX, close.frame.minX + 0.5, "the toolbar does not end left of Close")
        XCTAssertLessThan(crop.frame.maxY, screen.midY, "Crop and rotate is not at the top")
        XCTAssertLessThanOrEqual(crop.frame.maxX, close.frame.minX + 0.5, "Crop and rotate is not left of Close")
        XCTAssertEqual(crop.frame.midY, close.frame.midY, accuracy: 1, "Crop and rotate is not in the top row")

        crop.tap()

        XCTAssertTrue(crop.isSelected, "Crop and rotate does not read pressed while active")
        XCTAssertTrue(CameraUITests.element("camera-edit-ratio-square", in: app).exists, "no ratio pills")
        XCTAssertTrue(CameraUITests.element("camera-edit-rotate", in: app).exists, "no rotate button")

        crop.tap()

        XCTAssertFalse(crop.isSelected, "a second tap left Crop and rotate pressed")
    }

    /// AC4 (video): a clip's review shows no Crop and rotate; its toolbar holds only Add text (MSGR-31.18-IOS).
    @MainActor
    func testCropAndRotateIsNotShownForAClip() {
        let app = Self.review(extra: ["-msgr-ui-test-camera-capture", "video"])
        XCTAssertTrue(CameraUITests.element("camera-review-video", in: app).waitForExistence(timeout: UIWait.standard))

        XCTAssertFalse(CameraUITests.element("camera-edit-crop-rotate", in: app).exists, "Crop and rotate on a clip")
        XCTAssertTrue(CameraUITests.element("camera-edit-toolbar", in: app).exists, "a clip has no Add text toolbar")
        XCTAssertTrue(CameraUITests.element("camera-edit-add-text", in: app).exists, "Add text is missing on a clip")
    }

    /// AC2: Square + one turn (the review then shows the 30 × 40 fixture as 30 × 30), then Retake: the camera is shown
    /// and the capture directory (the DEBUG `ui-test-camera-store` probe's live file count) reads 0.
    @MainActor
    func testEditsThenRetakeShowTheCameraWithAnEmptyTemporaryDirectory() {
        let app = Self.review()
        let store = CameraUITests.element("ui-test-camera-store", in: app)
        XCTAssertTrue(store.waitForExistence(timeout: UIWait.standard), "the camera store probe is missing")
        Self.wait(for: store, value: "1", "the capture is not in the temporary directory")

        let crop = CameraUITests.element("camera-edit-crop-rotate", in: app)
        crop.tap()
        CameraUITests.element("camera-edit-ratio-square", in: app).tap()
        CameraUITests.element("camera-edit-rotate", in: app).tap()
        crop.tap()
        Self.wait(
            for: CameraUITests.element("camera-review-image", in: app), value: "30×30", "the edits were not applied"
        )

        app.buttons["camera-review-back"].tap()

        let shutter = app.buttons["camera-shutter"]
        XCTAssertTrue(shutter.waitForExistence(timeout: UIWait.standard), "the camera is not shown")
        Self.wait(for: store, value: "0", "the temporary directory is not empty after Retake")
    }

    /// Waits (bounded) until `element`'s accessibility value reads `value`.
    @MainActor
    private static func wait(for element: XCUIElement, value: String, _ message: String) {
        let predicate = NSPredicate(format: "value == %@", value)
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        let result = XCTWaiter.wait(for: [expectation], timeout: UIWait.standard)
        XCTAssertEqual(result, .completed, "\(message) (reads \(String(describing: element.value)))")
    }
}
