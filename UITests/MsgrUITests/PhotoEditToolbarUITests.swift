import XCTest

/// MSGR-31.8-IOS AC4: the review's edit toolbar holds the four tools of design/msgr/CameraSend.dc.html on one dark chip
/// — Crop and rotate, Draw, Add text, Blur faces — each a labelled toggle BUTTON whose pressed state is its selected
/// trait, measured at least 44 pt on each axis and laid out left to right without overlap; undo is "Undo stroke"; a
/// clip's review keeps only Add text. The white-with-dark-ink drawing is pinned by CameraEditToolbarRenderTests.
final class PhotoEditToolbarUITests: XCTestCase {
    private static let tools = [
        ("camera-edit-crop-rotate", "Crop and rotate"),
        ("camera-edit-draw", "Draw"),
        ("camera-edit-add-text", "Add text"),
        ("camera-edit-blur-faces", "Blur faces"),
    ]

    override func setUp() {
        continueAfterFailure = false
    }

    /// Each tool is on the toolbar, with exactly the listed label. A toggle-trait button is not listed under
    /// `app.buttons`, so every tool is looked up by identifier (like CameraSendUITests' Crop and rotate).
    @MainActor
    func testTheFourToolsAreLabelledButtonsOnTheToolbar() {
        let app = PhotoEditUITestSupport.review()
        let toolbar = CameraUITests.element("camera-edit-toolbar", in: app)
        XCTAssertTrue(toolbar.waitForExistence(timeout: UIWait.standard), "the edit toolbar is missing")

        for (identifier, label) in Self.tools {
            let button = CameraUITests.element(identifier, in: app)
            XCTAssertTrue(button.waitForExistence(timeout: UIWait.standard), "\(label) is missing")
            XCTAssertEqual(button.label, label)
            XCTAssertTrue(
                toolbar.frame.insetBy(dx: -0.5, dy: -0.5).contains(button.frame), "\(label) is not on the Edit toolbar"
            )
        }
    }

    /// Pressed states: none at first; tapping a tool presses exactly that one; tapping it again clears it.
    @MainActor
    func testEachToolReadsPressedOnlyWhileItIsTheActiveOne() {
        let app = PhotoEditUITestSupport.review()
        let tool = { (identifier: String) in CameraUITests.element(identifier, in: app) }
        for (identifier, label) in Self.tools {
            XCTAssertTrue(tool(identifier).waitForExistence(timeout: UIWait.standard), "\(label) is missing")
            XCTAssertFalse(tool(identifier).isSelected, "\(label) is pressed before any tap")
        }

        for (identifier, label) in Self.tools {
            tool(identifier).tap()

            for (other, otherLabel) in Self.tools {
                XCTAssertEqual(
                    tool(other).isSelected, other == identifier,
                    other == identifier ? "\(label) does not read pressed" : "\(otherLabel) is pressed beside \(label)"
                )
            }
            tool(identifier).tap()
            XCTAssertFalse(tool(identifier).isSelected, "a second tap left \(label) pressed")
        }
    }

    /// Measured: every button at least 44 pt on each axis, on screen, in the design's order, side by side, the chip as
    /// wide as four buttons and three 6 pt gaps, and clear of Retake and Close in the top row.
    @MainActor
    func testTheToolbarIsFourMeasuredTargetsInOrderAndClearOfTheTopRow() {
        let app = PhotoEditUITestSupport.review()
        let window = app.windows.firstMatch.frame
        let toolbar = CameraUITests.element("camera-edit-toolbar", in: app)
        XCTAssertTrue(toolbar.waitForExistence(timeout: UIWait.standard), "the edit toolbar is missing")

        let frames = Self.tools.map { CameraUITests.element($0.0, in: app).frame }
        for ((_, label), frame) in zip(Self.tools, frames) {
            XCTAssertGreaterThanOrEqual(frame.width, PhotoEditUITestSupport.target, "\(label) is narrower than 44 pt")
            XCTAssertGreaterThanOrEqual(frame.height, PhotoEditUITestSupport.target, "\(label) is shorter than 44 pt")
            XCTAssertTrue(window.insetBy(dx: -0.5, dy: -0.5).contains(frame), "\(label) is off screen")
        }
        for (left, right) in zip(frames, frames.dropFirst()) {
            XCTAssertLessThanOrEqual(left.maxX, right.minX + 0.5, "the tools are out of order or overlap")
            XCTAssertEqual(left.midY, right.midY, accuracy: 1, "the tools are not in one row")
        }
        XCTAssertEqual(toolbar.frame.width, 4 * 44 + 3 * 6, accuracy: 1, "the chip is not four buttons wide")

        let back = app.buttons["camera-review-back"]
        let close = app.buttons["camera-review-close"]
        XCTAssertFalse(toolbar.frame.intersects(back.frame), "the toolbar overlaps Retake")
        XCTAssertFalse(toolbar.frame.intersects(close.frame), "the toolbar overlaps Close")
    }

    /// Undo is labelled "Undo stroke".
    @MainActor
    func testUndoIsLabelledUndoStroke() {
        let app = PhotoEditUITestSupport.review()
        CameraUITests.element("camera-edit-draw", in: app).tap()

        let undo = CameraUITests.element("camera-edit-undo-stroke", in: app)
        XCTAssertTrue(undo.waitForExistence(timeout: UIWait.standard), "Undo stroke is missing")
        XCTAssertEqual(undo.label, "Undo stroke")
    }

    /// An edit tool applies to photos: a clip's review has no Blur faces, Crop and rotate or Draw — only Add text.
    @MainActor
    func testBlurFacesAndTheOtherPhotoToolsAreNotShownForAClip() {
        let app = PhotoEditUITestSupport.review(extra: ["-msgr-ui-test-camera-capture", "video"])
        XCTAssertTrue(CameraUITests.element("camera-review-video", in: app).waitForExistence(timeout: UIWait.standard))

        XCTAssertTrue(CameraUITests.element("camera-edit-add-text", in: app).exists, "a clip's toolbar lost Add text")
        for identifier in ["camera-edit-blur-faces", "camera-edit-crop-rotate", "camera-edit-draw"] {
            XCTAssertFalse(CameraUITests.element(identifier, in: app).exists, "\(identifier) is offered for a clip")
        }
    }
}
