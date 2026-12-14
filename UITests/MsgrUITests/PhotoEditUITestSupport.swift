import XCTest

/// MSGR-31.8-IOS: what the three photo-edit suites (PhotoEditToolbarUITests, PhotoEditBlurUITests,
/// PhotoEditSendUITests) share. The review is reached ONLY through `CameraUITests.openCamera` (the no-direct-launch
/// gate), on the DEBUG scripted camera; Blur faces' faces come from `-msgr-ui-test-camera-faces two`, because the
/// simulator's fixture photo is a 30 × 40 grey PNG with no face. Every wait is on an element's own signal, bounded by
/// `UIWait.standard` — never a fixed sleep.
enum PhotoEditUITestSupport {
    /// A frame laid out at exactly 44 pt can come back a few ULPs short after the accessibility frame's conversion.
    static let target: CGFloat = 44 - 0.001

    /// Opens the camera, takes a photo and waits for the review (the Send to sheet).
    @MainActor
    static func review(faces: Bool = false, extra: [String] = []) -> XCUIApplication {
        let launch = (faces ? ["-msgr-ui-test-camera-faces", "two"] : []) + extra
        let app = CameraUITests.openCamera(fixture: "fixture", extra: launch)
        let shutter = app.buttons["camera-shutter"]
        XCTAssertTrue(shutter.waitForExistence(timeout: UIWait.standard))
        shutter.tap()
        XCTAssertTrue(
            CameraUITests.element("camera-send-sheet", in: app).waitForExistence(timeout: UIWait.standard),
            "the review-and-send screen did not open"
        )
        return app
    }

    /// The blur areas' items, in index order of their identifiers.
    @MainActor
    static func blurItems(in app: XCUIApplication) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'camera-edit-blur-item-'"))
    }

    /// Waits (bounded) until exactly `count` blur areas are shown.
    @MainActor
    static func waitForBlurItems(_ count: Int, in app: XCUIApplication, _ message: String) {
        let query = blurItems(in: app)
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "count == %d", count), object: query)
        let result = XCTWaiter.wait(for: [expectation], timeout: UIWait.standard)
        XCTAssertEqual(result, .completed, "\(message) (\(query.count) blur items shown)")
    }

    /// Waits (bounded) until `element`'s accessibility value reads `value`.
    @MainActor
    static func wait(for element: XCUIElement, value: String, _ message: String) {
        let predicate = NSPredicate(format: "value == %@", value)
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        let result = XCTWaiter.wait(for: [expectation], timeout: UIWait.standard)
        XCTAssertEqual(result, .completed, "\(message) (reads \(String(describing: element.value)))")
    }

    /// One finger drag across `element` between two normalized offsets.
    @MainActor
    static func drag(on element: XCUIElement, from start: CGVector, to end: CGVector) {
        element.coordinate(withNormalizedOffset: start)
            .press(forDuration: 0.2, thenDragTo: element.coordinate(withNormalizedOffset: end))
    }

    /// Where the picture is drawn on screen: `camera-review-image` fills the review, and the picture is aspect-fitted
    /// inside it from the pixel size its value reads ("30×40"). The blur layer's own frame is not the picture.
    @MainActor
    static func fittedPicture(in app: XCUIApplication) -> CGRect {
        let image = CameraUITests.element("camera-review-image", in: app)
        let sides = (image.value as? String ?? "").split(separator: "×").compactMap { Double($0) }
        let frame = image.frame
        guard sides.count == 2, sides[0] > 0, sides[1] > 0 else {
            XCTFail("the review image does not read its pixel size (\(String(describing: image.value)))")
            return frame
        }
        let scale = min(frame.width / sides[0], frame.height / sides[1])
        let size = CGSize(width: sides[0] * scale, height: sides[1] * scale)
        return CGRect(
            x: frame.midX - size.width / 2, y: frame.midY - size.height / 2, width: size.width, height: size.height
        )
    }

    /// One finger drag between two unit points of `rect`, in screen coordinates.
    @MainActor
    static func drag(in app: XCUIApplication, over rect: CGRect, from start: CGPoint, to end: CGPoint) {
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let point = { (unit: CGPoint) in
            origin.withOffset(
                CGVector(dx: rect.minX + unit.x * rect.width, dy: rect.minY + unit.y * rect.height)
            )
        }
        point(start).press(forDuration: 0.2, thenDragTo: point(end))
    }

    /// Crop Square, one stroke, the text "Hi" and Blur faces (waiting for the two scripted faces' areas): the four
    /// edits of AC5, through the toolbar's own buttons.
    @MainActor
    static func applyFourEdits(in app: XCUIApplication) {
        let crop = CameraUITests.element("camera-edit-crop-rotate", in: app)
        XCTAssertTrue(crop.waitForExistence(timeout: UIWait.standard), "Crop and rotate is missing")
        crop.tap()
        CameraUITests.element("camera-edit-ratio-square", in: app).tap()
        crop.tap()

        CameraUITests.element("camera-edit-draw", in: app).tap()
        let area = CameraUITests.element("camera-edit-draw-area", in: app)
        XCTAssertTrue(area.waitForExistence(timeout: UIWait.standard), "the drawing area is missing")
        drag(on: area, from: CGVector(dx: 0.2, dy: 0.55), to: CGVector(dx: 0.8, dy: 0.55))
        wait(for: area, value: "1 stroke", "the drag did not leave a stroke")

        CameraUITests.element("camera-edit-add-text", in: app).tap()
        let field = CameraUITests.element("camera-edit-text-field", in: app)
        XCTAssertTrue(field.waitForExistence(timeout: UIWait.standard), "Add text's field did not open")
        field.typeText("Hi")
        CameraUITests.element("camera-edit-text-done", in: app).tap()

        let blur = CameraUITests.element("camera-edit-blur-faces", in: app)
        XCTAssertTrue(blur.waitForExistence(timeout: UIWait.standard), "Blur faces is missing")
        blur.tap()
        waitForBlurItems(2, in: app, "Blur faces did not show the two detected faces")
    }
}
