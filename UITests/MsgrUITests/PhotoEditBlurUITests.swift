import XCTest

/// MSGR-31.8-IOS AC3 on the DEBUG scripted camera (`-msgr-ui-test-camera fixture`) with two scripted faces
/// (`-msgr-ui-test-camera-faces two`; the simulator's photo has no face, and Vision itself is proven by the macOS
/// XCTests): turning Blur faces on shows one outlined area per detected face, a drag adds one, a tap removes one, and
/// putting the tool away hides the outlines without dropping the areas. Layout is MEASURED (frames), never presence
/// alone. That the outline is DASHED is not observable here; CameraBlurOverlayRenderTests samples it.
final class PhotoEditBlurUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    private static func blurring() -> XCUIApplication {
        let app = PhotoEditUITestSupport.review(faces: true)
        let blur = CameraUITests.element("camera-edit-blur-faces", in: app)
        XCTAssertTrue(blur.waitForExistence(timeout: UIWait.standard), "Blur faces is missing on a photo")
        blur.tap()
        return app
    }

    /// The two detected areas: shown, counted, each a measured 44 pt target inside the picture, not overlapping.
    @MainActor
    func testTheTwoDetectedFacesAreShownAsMeasuredNonOverlappingAreas() {
        let app = Self.blurring()

        PhotoEditUITestSupport.waitForBlurItems(2, in: app, "the two detected faces were not shown")
        let container = CameraUITests.element("camera-edit-blur-area", in: app)
        PhotoEditUITestSupport.wait(for: container, value: "2 blur areas", "the layer does not count its areas")
        let image = CameraUITests.element("camera-review-image", in: app).frame
        let items = PhotoEditUITestSupport.blurItems(in: app).allElementsBoundByIndex.map(\.frame)
        let target = PhotoEditUITestSupport.target
        for (index, frame) in items.enumerated() {
            XCTAssertFalse(frame.isEmpty, "area \(index) has no frame")
            XCTAssertGreaterThanOrEqual(frame.width, target, "area \(index) is narrower than 44 pt")
            XCTAssertGreaterThanOrEqual(frame.height, target, "area \(index) is shorter than 44 pt")
            XCTAssertTrue(image.insetBy(dx: -0.5, dy: -0.5).contains(frame), "area \(index) is outside the picture")
        }
        XCTAssertFalse(items[0].intersects(items[1]), "the two faces' areas overlap")
        XCTAssertLessThan(items[0].midX, items[1].midX, "the faces are not left to right")
    }

    /// A drag across an empty part of the picture (below the scripted faces, which end above half its height) adds a
    /// third area centred on the drag.
    @MainActor
    func testADragAddsAnAreaCentredOnTheDrag() {
        let app = Self.blurring()
        PhotoEditUITestSupport.waitForBlurItems(2, in: app, "the two detected faces were not shown")
        let container = CameraUITests.element("camera-edit-blur-area", in: app)
        let picture = PhotoEditUITestSupport.fittedPicture(in: app)

        PhotoEditUITestSupport.drag(
            in: app, over: picture, from: CGPoint(x: 0.2, y: 0.56), to: CGPoint(x: 0.8, y: 0.68)
        )

        PhotoEditUITestSupport.waitForBlurItems(3, in: app, "a drag did not add an area")
        PhotoEditUITestSupport.wait(for: container, value: "3 blur areas", "the layer does not count the new area")
        let added = CameraUITests.element("camera-edit-blur-item-2", in: app).frame
        let centre = CGPoint(x: picture.minX + picture.width * 0.5, y: picture.minY + picture.height * 0.62)
        XCTAssertEqual(added.midX, centre.x, accuracy: 24, "the new area is not under the drag")
        XCTAssertEqual(added.midY, centre.y, accuracy: 24, "the new area is not under the drag")
    }

    /// A tap on an area removes that one; the others stay where they were.
    @MainActor
    func testATapOnAnAreaRemovesOnlyThatArea() {
        let app = Self.blurring()
        PhotoEditUITestSupport.waitForBlurItems(2, in: app, "the two detected faces were not shown")
        let removed = CameraUITests.element("camera-edit-blur-item-0", in: app).frame
        let kept = CameraUITests.element("camera-edit-blur-item-1", in: app).frame

        CameraUITests.element("camera-edit-blur-item-0", in: app).tap()

        PhotoEditUITestSupport.waitForBlurItems(1, in: app, "a tap did not remove the area")
        PhotoEditUITestSupport.wait(
            for: CameraUITests.element("camera-edit-blur-area", in: app), value: "1 blur area", "the count is stale"
        )
        let remaining = CameraUITests.element("camera-edit-blur-item-0", in: app).frame
        XCTAssertNotEqual(remaining, removed, "the tapped area is still shown")
        XCTAssertEqual(remaining.midX, kept.midX, accuracy: 1, "the other area moved")
        XCTAssertEqual(remaining.midY, kept.midY, accuracy: 1, "the other area moved")
    }

    /// Putting Blur faces away hides the outlines but keeps the areas: turning it back on shows the same two, with no
    /// second detection adding duplicates.
    @MainActor
    func testTheOutlinesFollowTheToolAndTheAreasAreKept() {
        let app = Self.blurring()
        PhotoEditUITestSupport.waitForBlurItems(2, in: app, "the two detected faces were not shown")
        let blur = CameraUITests.element("camera-edit-blur-faces", in: app)

        blur.tap()
        PhotoEditUITestSupport.waitForBlurItems(0, in: app, "the outlines stayed after Blur faces was put away")
        XCTAssertFalse(CameraUITests.element("camera-edit-blur-area", in: app).exists, "the layer stayed")

        blur.tap()
        PhotoEditUITestSupport.waitForBlurItems(2, in: app, "the areas were lost or duplicated")
    }
}
