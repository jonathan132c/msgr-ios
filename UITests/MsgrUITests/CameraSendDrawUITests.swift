import XCTest

/// MSGR-31.17-IOS AC3: the review's Draw tool (design/msgr/CameraSend.dc.html `tools`: Draw "✎") after a shutter tap
/// on the DEBUG scripted camera (`-msgr-ui-test-camera fixture`). Draw is a pressed-state toggle on the Edit toolbar,
/// at least 44 pt; its panel offers three pen widths, the colours white, ink-blue, ink-purple, warn-1 and tint-green,
/// and Undo stroke; a clip's review has no Draw. The colour VALUES are pinned by TokensCameraPenTests, the drawn
/// white-with-dark-ink look by CameraEditToolbarRenderTests.
final class CameraSendDrawUITests: XCTestCase {
    /// A frame laid out at exactly 44 pt can come back a few ULPs short after the accessibility frame's conversion.
    private static let target: CGFloat = 44 - 0.001
    private static let widths = ["thin", "medium", "thick"]
    private static let colors = ["white", "ink-blue", "ink-purple", "warn-1", "tint-green"]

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
            "the review-and-send screen did not open"
        )
        return app
    }

    /// Opens a photo's review and turns Draw on.
    @MainActor
    private static func drawing() -> XCUIApplication {
        let app = review()
        let draw = CameraUITests.element("camera-edit-draw", in: app)
        XCTAssertTrue(draw.waitForExistence(timeout: UIWait.standard), "Draw is missing on a photo")
        draw.tap()
        XCTAssertTrue(
            CameraUITests.element("camera-edit-draw-panel", in: app).waitForExistence(timeout: UIWait.standard),
            "Draw's panel did not open"
        )
        return app
    }

    @MainActor
    private static func assertTarget(_ element: XCUIElement, in window: CGRect, _ name: String) {
        XCTAssertTrue(element.exists, "\(name) is missing")
        XCTAssertGreaterThanOrEqual(element.frame.width, target, "\(name) is narrower than 44 pt")
        XCTAssertGreaterThanOrEqual(element.frame.height, target, "\(name) is shorter than 44 pt")
        XCTAssertTrue(window.insetBy(dx: -0.5, dy: -0.5).contains(element.frame), "\(name) is off screen")
    }

    // MARK: The toolbar button

    /// A toggle labelled "Draw" whose pressed state flips, measured at least 44 × 44 pt, on the Edit toolbar in the top
    /// row left of Close; it is the only active tool.
    @MainActor
    func testDrawIsAPressedStateToggleOnTheToolbar() {
        let app = Self.review()
        let draw = CameraUITests.element("camera-edit-draw", in: app)
        XCTAssertTrue(draw.waitForExistence(timeout: UIWait.standard), "Draw is missing on a photo")
        XCTAssertEqual(draw.label, "Draw")
        XCTAssertFalse(draw.isSelected)
        XCTAssertGreaterThanOrEqual(draw.frame.width, Self.target, "Draw is narrower than 44 pt")
        XCTAssertGreaterThanOrEqual(draw.frame.height, Self.target, "Draw is shorter than 44 pt")
        let toolbar = CameraUITests.element("camera-edit-toolbar", in: app)
        let close = app.buttons["camera-review-close"]
        XCTAssertTrue(toolbar.frame.insetBy(dx: -0.5, dy: -0.5).contains(draw.frame), "Draw is not on the Edit toolbar")
        XCTAssertLessThanOrEqual(draw.frame.maxX, close.frame.minX + 0.5, "Draw is not left of Close")
        XCTAssertEqual(draw.frame.midY, close.frame.midY, accuracy: 1, "Draw is not in the top row")

        let crop = CameraUITests.element("camera-edit-crop-rotate", in: app)
        crop.tap()
        draw.tap()

        XCTAssertTrue(draw.isSelected, "Draw does not read pressed while active")
        XCTAssertFalse(crop.isSelected, "Crop and rotate stayed pressed beside Draw")

        draw.tap()

        XCTAssertFalse(draw.isSelected, "a second tap left Draw pressed")
        XCTAssertFalse(CameraUITests.element("camera-edit-draw-panel", in: app).exists, "the panel stayed open")
        // MSGR-11.238-IOS: the live-ink overlay stays mounted, but never exposes the drawing area while Draw is off.
        XCTAssertFalse(
            CameraUITests.element("camera-edit-draw-area", in: app).exists, "the drawing area stayed after Draw was off"
        )
    }

    // MARK: The pen

    /// Three widths, the five palette colours and Undo stroke, each a measured 44 pt target on screen; a pick is
    /// exclusive.
    @MainActor
    func testThePenOffersThreeWidthsFiveColoursAndUndoStroke() {
        let app = Self.drawing()
        let window = app.windows.firstMatch.frame
        let any = app.descendants(matching: .any)

        XCTAssertEqual(
            any.matching(NSPredicate(format: "identifier BEGINSWITH 'camera-edit-pen-width-'")).count, 3,
            "the pen does not offer exactly three widths"
        )
        for width in Self.widths {
            Self.assertTarget(CameraUITests.element("camera-edit-pen-width-\(width)", in: app), in: window, width)
        }
        XCTAssertEqual(
            any.matching(NSPredicate(format: "identifier BEGINSWITH 'camera-edit-pen-color-'")).count, 5,
            "the pen does not offer exactly five colours"
        )
        for color in Self.colors {
            Self.assertTarget(CameraUITests.element("camera-edit-pen-color-\(color)", in: app), in: window, color)
        }
        let undo = CameraUITests.element("camera-edit-undo-stroke", in: app)
        Self.assertTarget(undo, in: window, "Undo stroke")
        XCTAssertEqual(undo.label, "Undo stroke")

        let thick = CameraUITests.element("camera-edit-pen-width-thick", in: app)
        thick.tap()
        XCTAssertTrue(thick.isSelected, "the thick pen does not read picked")
        XCTAssertFalse(CameraUITests.element("camera-edit-pen-width-medium", in: app).isSelected, "two widths picked")

        let purple = CameraUITests.element("camera-edit-pen-color-ink-purple", in: app)
        purple.tap()
        XCTAssertTrue(purple.isSelected, "ink-purple does not read picked")
        XCTAssertFalse(CameraUITests.element("camera-edit-pen-color-white", in: app).isSelected, "two colours picked")
    }

    // MARK: Video

    /// A clip's review shows no Draw and no pen control; its toolbar holds only MSGR-31.18-IOS's Add text.
    @MainActor
    func testDrawIsNotShownForAClip() {
        let app = Self.review(extra: ["-msgr-ui-test-camera-capture", "video"])
        XCTAssertTrue(CameraUITests.element("camera-review-video", in: app).waitForExistence(timeout: UIWait.standard))

        XCTAssertFalse(CameraUITests.element("camera-edit-draw", in: app).exists, "Draw is offered for a clip")
        XCTAssertTrue(CameraUITests.element("camera-edit-add-text", in: app).exists, "a clip's toolbar lost Add text")
        let pen = NSPredicate(format: "identifier BEGINSWITH 'camera-edit-pen'")
        XCTAssertEqual(app.descendants(matching: .any).matching(pen).count, 0, "a pen control is offered for a clip")
    }

    // MARK: Strokes

    /// Three strokes read "3 strokes", Undo stroke "2 strokes"; a downward drag while drawing never asks to discard.
    @MainActor
    func testStrokesUndoAndNoSwipeDiscardWhileDrawing() {
        let app = Self.drawing()
        let area = CameraUITests.element("camera-edit-draw-area", in: app)
        XCTAssertTrue(area.waitForExistence(timeout: UIWait.standard), "the drawing area is missing")
        Self.wait(for: area, value: "No strokes", "a fresh photo already carries strokes")

        // Below the two-row panel and above the options row, which both lie over the photo.
        for row in [0.5, 0.6, 0.7] {
            Self.stroke(on: area, from: CGVector(dx: 0.2, dy: row), to: CGVector(dx: 0.8, dy: row))
        }
        Self.wait(for: area, value: "3 strokes", "three drags did not leave three strokes")

        CameraUITests.element("camera-edit-undo-stroke", in: app).tap()
        Self.wait(for: area, value: "2 strokes", "Undo stroke did not remove one stroke")

        // A long downward drag (well past the swipe-down distance): a stroke, never the swipe-down discard.
        Self.stroke(on: area, from: CGVector(dx: 0.5, dy: 0.45), to: CGVector(dx: 0.5, dy: 0.95))
        Self.wait(for: area, value: "3 strokes", "the downward drag was not a stroke")
        XCTAssertFalse(app.buttons["Discard"].exists, "a drag while drawing asked to discard the photo")
    }

    /// Draw, a stroke, then Retake: the camera is shown and the capture directory (the DEBUG `ui-test-camera-store`
    /// probe's live file count) reads 0 — no edit was written to disk.
    @MainActor
    func testDrawThenRetakeEmptiesTheTemporaryDirectory() {
        let app = Self.drawing()
        let store = CameraUITests.element("ui-test-camera-store", in: app)
        XCTAssertTrue(store.waitForExistence(timeout: UIWait.standard), "the camera store probe is missing")
        Self.wait(for: store, value: "1", "the capture is not in the temporary directory")
        let area = CameraUITests.element("camera-edit-draw-area", in: app)
        Self.stroke(on: area, from: CGVector(dx: 0.2, dy: 0.6), to: CGVector(dx: 0.8, dy: 0.6))
        Self.wait(for: area, value: "1 stroke", "the drag did not leave a stroke")
        Self.wait(for: store, value: "1", "a stroke was written to the temporary directory")

        app.buttons["camera-review-back"].tap()

        let shutter = app.buttons["camera-shutter"]
        XCTAssertTrue(shutter.waitForExistence(timeout: UIWait.standard), "the camera is not shown")
        Self.wait(for: store, value: "0", "the temporary directory is not empty after Retake")
    }

    /// One finger drag across `element` between two normalized offsets.
    @MainActor
    private static func stroke(on element: XCUIElement, from start: CGVector, to end: CGVector) {
        element.coordinate(withNormalizedOffset: start)
            .press(forDuration: 0.05, thenDragTo: element.coordinate(withNormalizedOffset: end))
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
