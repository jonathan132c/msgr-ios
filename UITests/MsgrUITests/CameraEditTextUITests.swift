import XCTest

/// MSGR-31.18-IOS: the review's Add text tool (design/msgr/CameraSend.dc.html: `['text', 'Add text', 'Aa']` on the
/// Edit toolbar) after a shutter tap on the DEBUG scripted camera (`-msgr-ui-test-camera fixture`). The review and its
/// model are production; a UI-test launch never sends anything over the network.
final class CameraEditTextUITests: XCTestCase {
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
            "the review-and-send screen did not appear"
        )
        return app
    }

    /// Waits (bounded) until `condition` holds, re-reading the element each time.
    @MainActor
    private static func wait(_ message: String, until condition: @escaping () -> Bool) {
        let predicate = NSPredicate { _, _ in condition() }
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: UIWait.standard), .completed, message)
    }

    /// AC3: a button labelled "Add text" whose pressed state flips, measured at least 44 × 44 pt, on the Edit toolbar
    /// right of Crop and rotate.
    @MainActor
    func testAddTextIsAPressedStateToggleOfAtLeast44Points() {
        let app = Self.review()
        // A toggle-trait button is looked up by identifier, like Crop and rotate.
        let addText = CameraUITests.element("camera-edit-add-text", in: app)
        XCTAssertTrue(addText.waitForExistence(timeout: UIWait.standard), "Add text is missing on a photo")
        XCTAssertEqual(addText.label, "Add text")
        XCTAssertFalse(addText.isSelected)
        XCTAssertGreaterThanOrEqual(addText.frame.width, 44 - 0.001, "Add text is narrower than 44 pt")
        XCTAssertGreaterThanOrEqual(addText.frame.height, 44 - 0.001, "Add text is shorter than 44 pt")
        let toolbar = CameraUITests.element("camera-edit-toolbar", in: app)
        let crop = CameraUITests.element("camera-edit-crop-rotate", in: app)
        XCTAssertTrue(toolbar.frame.insetBy(dx: -0.5, dy: -0.5).contains(addText.frame), "not on the Edit toolbar")
        XCTAssertGreaterThanOrEqual(addText.frame.minX, crop.frame.maxX - 0.5, "Add text is not right of Crop")

        addText.tap()

        XCTAssertTrue(addText.isSelected, "Add text does not read pressed while active")
        XCTAssertTrue(
            CameraUITests.element("camera-edit-text-field", in: app).waitForExistence(timeout: UIWait.standard),
            "no text field while Add text is active"
        )

        addText.tap()

        XCTAssertFalse(addText.isSelected, "a second tap left Add text pressed")
    }

    /// AC2 (toolbar): a clip's Edit toolbar holds exactly one tool, Add text.
    @MainActor
    func testAClipsToolbarShowsOnlyAddText() {
        let app = Self.review(extra: ["-msgr-ui-test-camera-capture", "video"])
        let toolbar = CameraUITests.element("camera-edit-toolbar", in: app)
        XCTAssertTrue(toolbar.waitForExistence(timeout: UIWait.standard), "a clip shows no Edit toolbar")

        let tools = toolbar.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "camera-edit-"))
        XCTAssertEqual(tools.count, 1, "a clip's toolbar does not hold exactly one tool")
        XCTAssertEqual(tools.firstMatch.identifier, "camera-edit-add-text")
        XCTAssertEqual(tools.firstMatch.label, "Add text")
        XCTAssertFalse(CameraUITests.element("camera-edit-crop-rotate", in: app).exists)
    }

    /// Typed text is placed over the photo; a drag moves it (measured) and a pinch grows it (measured).
    @MainActor
    func testTypedTextCanBeDraggedAndPinched() {
        let app = Self.review()
        CameraUITests.element("camera-edit-add-text", in: app).tap()
        let field = CameraUITests.element("camera-edit-text-field", in: app)
        XCTAssertTrue(field.waitForExistence(timeout: UIWait.standard))
        field.tap()
        field.typeText("Hi")
        CameraUITests.element("camera-edit-text-done", in: app).tap()

        let item = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "camera-edit-text-item-")).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: UIWait.standard), "the typed text was not placed")
        XCTAssertEqual(item.label, "Hi")

        let before = item.frame
        let start = item.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.2, thenDragTo: start.withOffset(CGVector(dx: -80, dy: 60)))
        Self.wait("the drag did not move the text") {
            hypot(item.frame.midX - before.midX, item.frame.midY - before.midY) > 40
        }

        let moved = item.frame
        item.pinch(withScale: 2, velocity: 1)
        Self.wait("the pinch did not grow the text") { item.frame.height > moved.height * 1.3 }
    }

    /// Types `text`, presses Done and returns the placed item (it lands at the picture's centre).
    @MainActor
    private static func placeText(_ text: String, in app: XCUIApplication) -> XCUIElement {
        CameraUITests.element("camera-edit-add-text", in: app).tap()
        let field = CameraUITests.element("camera-edit-text-field", in: app)
        XCTAssertTrue(field.waitForExistence(timeout: UIWait.standard))
        field.tap()
        field.typeText(text)
        CameraUITests.element("camera-edit-text-done", in: app).tap()
        let item = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "camera-edit-text-item-")).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: UIWait.standard), "the typed text was not placed")
        return item
    }

    /// MSGR-11.260-IOS: with Draw active a stroke that STARTS on a text item draws (the stroke count reads "1 stroke")
    /// and leaves the text where it was; before, the item's own drag won the touch and moved it.
    @MainActor
    func testWithDrawActiveAStrokeStartingOnTextDrawsAndLeavesTheTextInPlace() {
        let app = Self.review()
        let item = Self.placeText("Hi", in: app)
        CameraUITests.element("camera-edit-draw", in: app).tap()
        let area = CameraUITests.element("camera-edit-draw-area", in: app)
        XCTAssertTrue(area.waitForExistence(timeout: UIWait.standard), "Draw shows no drawing area")
        let before = item.frame

        let start = item.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 100, dy: 0)))

        Self.wait("the stroke that started on the text was not drawn") { (area.value as? String) == "1 stroke" }
        XCTAssertEqual(item.frame.midX, before.midX, accuracy: 1, "the stroke moved the text sideways")
        XCTAssertEqual(item.frame.midY, before.midY, accuracy: 1, "the stroke moved the text vertically")
    }

    /// MSGR-11.260-IOS: an item pinched down to its smallest keeps a measured frame of at least 44 x 44 pt, and reads
    /// its size ("Size 100 %", then "Size 50 %") to VoiceOver.
    @MainActor
    func testASmallTextItemKeepsA44PointTarget() {
        let app = Self.review()
        let item = Self.placeText("Hi", in: app)
        XCTAssertEqual(item.value as? String, "Size 100 %", "VoiceOver is not told the item's size")
        // Two pinches: one may stop short of the 0.5 minimum, and the clamp holds the second there.
        item.pinch(withScale: 0.5, velocity: -1)
        item.pinch(withScale: 0.5, velocity: -1)
        Self.wait("the pinches did not shrink the text to its smallest") { (item.value as? String) == "Size 50 %" }

        XCTAssertGreaterThanOrEqual(item.frame.width, 44 - 0.5, "the item is narrower than 44 pt")
        XCTAssertGreaterThanOrEqual(item.frame.height, 44 - 0.5, "the item is shorter than 44 pt")
    }
}
