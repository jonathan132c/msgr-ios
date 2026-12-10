import XCTest

/// MSGR-31.2-IOS: the chat list's Camera button opens the full-screen camera (design/msgr/Camera.dc.html). The
/// simulator has no camera, so every launch drives the DEBUG-only scripted device (`-msgr-ui-test-camera fixture` /
/// `denied` / `lenses-wide-tele`, UITestLaunchMode+Camera.swift) — the production chat list, button, sheet, model,
/// store and screens are all real.
final class CameraUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    // MARK: AC1

    /// Camera opens the sheet on the rear lens at 1× in Photo mode: the 1× pill checked, Photo selected.
    @MainActor
    func testCameraOpensRearOneXPhoto() {
        let app = Self.openCamera(fixture: "fixture")

        let oneX = app.buttons["camera-zoom-1"]
        XCTAssertTrue(oneX.waitForExistence(timeout: UIWait.standard), "the zoom pills never appeared")
        XCTAssertTrue(oneX.isSelected, "the 1× pill is not checked")
        XCTAssertFalse(app.buttons["camera-zoom-0.5"].isSelected)
        XCTAssertFalse(app.buttons["camera-zoom-2"].isSelected)
        XCTAssertTrue(app.buttons["camera-mode-photo"].isSelected, "Photo is not the selected mode")
        XCTAssertFalse(app.buttons["camera-mode-video"].isSelected)
        XCTAssertTrue(Self.element("camera-viewfinder", in: app).exists, "a granted camera drew no viewfinder")
        XCTAssertEqual(app.buttons["camera-flip"].label, "Switch to front camera", "the camera did not open rear")
    }

    // MARK: AC3

    /// Denied access: the in-screen message and Open Settings, and NO viewfinder — absent, not hidden.
    @MainActor
    func testDeniedShowsMessageAndOpenSettingsWithoutAViewfinder() {
        let app = Self.openCamera(fixture: "denied")

        let settings = app.buttons["camera-open-settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: UIWait.standard), "Open Settings never appeared")
        XCTAssertEqual(settings.label, "Open Settings")
        XCTAssertGreaterThanOrEqual(settings.frame.height, 44)
        XCTAssertTrue(app.staticTexts["camera-denied-message"].exists, "the in-screen message is missing")
        XCTAssertFalse(Self.element("camera-viewfinder", in: app).exists, "a denied camera attached a viewfinder")
        XCTAssertFalse(app.buttons["camera-zoom-1"].exists, "a denied camera drew zoom pills")
        // MSGR-11.216-IOS: the shutter and Flip are drawn disabled, never live controls that silently do nothing.
        XCTAssertTrue(app.buttons["camera-shutter"].exists)
        XCTAssertFalse(app.buttons["camera-shutter"].isEnabled, "a denied camera drew an enabled shutter")
        XCTAssertFalse(app.buttons["camera-flip"].isEnabled, "a denied camera drew an enabled Flip")
    }

    /// MSGR-11.216-IOS: a swipe down closes the sheet while review is showing, as it does on the viewfinder — since
    /// MSGR-31.14-IOS only after "Discard photo?" is answered Discard.
    @MainActor
    func testSwipeDownOnReviewClosesTheCamera() {
        let app = Self.openCamera(fixture: "fixture")
        let shutter = app.buttons["camera-shutter"]
        XCTAssertTrue(shutter.waitForExistence(timeout: UIWait.standard))
        shutter.tap()
        let image = Self.element("camera-review-image", in: app)
        XCTAssertTrue(image.waitForExistence(timeout: UIWait.standard), "the review never opened")

        Self.swipeDown(on: image)
        let discard = app.buttons["Discard"]
        XCTAssertTrue(discard.waitForExistence(timeout: UIWait.standard), "a swipe down did not ask to discard")
        discard.tap()

        XCTAssertTrue(
            app.buttons["chats-camera"].waitForExistence(timeout: UIWait.standard),
            "a swipe down on review did not close the camera"
        )
    }

    /// The viewfinder's swipe down still closes the camera (unchanged by moving the gesture into a shared modifier).
    @MainActor
    func testSwipeDownOnTheViewfinderClosesTheCamera() {
        let app = Self.openCamera(fixture: "fixture")
        let viewfinder = Self.element("camera-viewfinder", in: app)
        XCTAssertTrue(viewfinder.waitForExistence(timeout: UIWait.standard))

        Self.swipeDown(on: viewfinder)

        XCTAssertTrue(
            app.buttons["chats-camera"].waitForExistence(timeout: UIWait.standard),
            "a swipe down on the viewfinder did not close the camera"
        )
    }

    /// MSGR-11.216-IOS: the decorative grid is not a VoiceOver element while it is on; the Grid toggle says it is on.
    @MainActor
    func testTheGridOverlayIsNotAnAccessibilityElement() {
        let app = Self.openCamera(fixture: "fixture")
        let grid = app.buttons["camera-grid"]
        XCTAssertTrue(grid.waitForExistence(timeout: UIWait.standard))
        grid.tap()
        XCTAssertTrue(grid.isSelected, "the Grid toggle does not read selected while the grid is on")
        XCTAssertEqual(grid.label, "Hide grid")
        // Scoped to the viewfinder, where the overlay is drawn: XCUITest also lists the toggle's own glyph (an Image
        // labelled "Grid" under `camera-grid`) though VoiceOver reads only the button, so an app-wide query matches it.
        let viewfinder = Self.element("camera-viewfinder", in: app)
        XCTAssertTrue(viewfinder.exists)
        XCTAssertEqual(
            viewfinder.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Grid")).count,
            0,
            "the grid overlay is a VoiceOver element"
        )
        XCTAssertFalse(Self.element("camera-grid-overlay", in: app).exists, "the grid overlay is a VoiceOver element")
    }

    /// A long downward drag from the element's upper part (well past `cameraDismissSwipeDistance`).
    @MainActor
    static func swipeDown(on element: XCUIElement) {
        let start = element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
        let end = start.withOffset(CGVector(dx: 0, dy: 300))
        start.press(forDuration: 0.05, thenDragTo: end)
    }

    // MARK: AC4

    /// The shutter in Photo mode opens review holding the fixture device's photo (its 30 × 40 size), with Back
    /// ("Retake", MSGR-31.14-IOS) and Close; Back returns to the camera.
    @MainActor
    func testShutterOpensReviewWithTheCapture() {
        let app = Self.openCamera(fixture: "fixture")
        let shutter = app.buttons["camera-shutter"]
        XCTAssertTrue(shutter.waitForExistence(timeout: UIWait.standard))

        shutter.tap()

        let image = Self.element("camera-review-image", in: app)
        XCTAssertTrue(image.waitForExistence(timeout: UIWait.standard), "the review never opened")
        XCTAssertEqual(image.value as? String, "30×40", "the review does not hold the captured image")
        XCTAssertTrue(app.buttons["camera-review-close"].exists)
        let back = app.buttons["camera-review-back"]
        XCTAssertEqual(back.label, "Retake")
        back.tap()
        XCTAssertTrue(app.buttons["camera-shutter"].waitForExistence(timeout: UIWait.standard), "Back did not return")
        XCTAssertFalse(Self.element("camera-review-image", in: app).exists)
    }

    // MARK: AC7 (end to end; the mapping itself is CameraLensPillsTests)

    @MainActor
    func testADeviceWithoutAnUltraWideHasNoHalfPill() {
        let app = Self.openCamera(fixture: "lenses-wide-tele")
        XCTAssertTrue(app.buttons["camera-zoom-1"].waitForExistence(timeout: UIWait.standard))
        XCTAssertTrue(app.buttons["camera-zoom-2"].exists)
        XCTAssertFalse(app.buttons["camera-zoom-0.5"].exists, "a .5 pill without an ultra-wide lens")
    }

    // MARK: AC9

    /// Every control carries the ticket's label and a measured frame of at least 44 × 44 pt.
    @MainActor
    func testEveryControlCarriesItsLabelAndIsAtLeastFortyFourPoints() {
        let app = Self.openCamera(fixture: "fixture")
        XCTAssertTrue(app.buttons["camera-shutter"].waitForExistence(timeout: UIWait.standard))
        let expected = [
            "camera-close": "Close camera",
            "camera-flash": "Flash Auto",
            "camera-grid": "Show grid",
            "camera-zoom-0.5": "Zoom .5×",
            "camera-zoom-1": "Zoom 1×",
            "camera-zoom-2": "Zoom 2×",
            "camera-mode-photo": "Photo",
            "camera-mode-video": "Video",
            "camera-picker": "Choose from your photos",
            "camera-shutter": "Take photo",
            "camera-flip": "Switch to front camera",
        ]
        // A frame laid out at exactly 44 pt can come back a few ULPs short (43.99999999999997 on iOS 17.5) after the
        // accessibility frame's coordinate conversion; a thousandth of a point is far below any real shortfall.
        let target: CGFloat = 44 - 0.001
        for (identifier, label) in expected.sorted(by: { $0.key < $1.key }) {
            let control = app.buttons[identifier]
            XCTAssertTrue(control.exists, "\(identifier) is missing")
            XCTAssertEqual(control.label, label, identifier)
            XCTAssertGreaterThanOrEqual(control.frame.width, target, "\(identifier) is narrower than 44 pt")
            XCTAssertGreaterThanOrEqual(control.frame.height, target, "\(identifier) is shorter than 44 pt")
        }
        app.buttons["camera-grid"].tap()
        XCTAssertEqual(app.buttons["camera-grid"].label, "Hide grid")
        let status = Self.element("camera-status", in: app)
        XCTAssertTrue(status.exists, "the status line is missing")
        XCTAssertEqual(status.label, "Nothing is saved until you send")
    }

    /// Any element by identifier, whatever type SwiftUI exposes it as.
    @MainActor
    static func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    /// Launches the seeded chat list with the camera fixture and taps the header's Camera button.
    @MainActor
    static func openCamera(fixture: String, extra: [String] = []) -> XCUIApplication {
        let app = MsgrLaunch.app(
            arguments: [
                "-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "artboard",
                "-msgr-ui-test-camera", fixture,
            ] + extra
        )
        tapCamera(in: app)
        return app
    }

    /// Taps Camera on the chat list and waits for the sheet.
    @MainActor
    static func tapCamera(in app: XCUIApplication) {
        let camera = app.buttons["chats-camera"]
        XCTAssertTrue(camera.waitForExistence(timeout: UIWait.standard), "the chat list's Camera button is missing")
        camera.tap()
        chooseCamera(in: app)
        XCTAssertTrue(
            app.buttons["camera-close"].waitForExistence(timeout: UIWait.standard),
            "Camera did not open the camera sheet"
        )
    }

    @MainActor
    static func chooseCamera(in app: XCUIApplication) {
        let camera = element("media-source-camera", in: app)
        XCTAssertTrue(camera.waitForExistence(timeout: UIWait.standard))
        camera.tap()
    }
}

/// MSGR-31.2-IOS (AC6): Flash Off and the grid survive closing the camera and relaunching the app.
final class CameraPersistenceUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testFlashOffAndTheGridSurviveARelaunch() {
        let store = ["-msgr-ui-test-store", "camera-\(UUID().uuidString)"]
        let app = CameraUITests.openCamera(fixture: "fixture", extra: store)
        XCTAssertEqual(app.buttons["camera-flash"].label, "Flash Auto", "a fresh device does not start at Auto")
        // The grid overlay is hidden from VoiceOver (MSGR-11.216-IOS); the Grid toggle reads its state.
        XCTAssertEqual(app.buttons["camera-grid"].label, "Show grid", "the grid is not off by default")

        app.buttons["camera-flash"].tap()
        app.buttons["camera-flash"].tap()
        XCTAssertEqual(app.buttons["camera-flash"].label, "Flash Off")
        app.buttons["camera-grid"].tap()
        XCTAssertEqual(app.buttons["camera-grid"].label, "Hide grid")
        XCTAssertTrue(app.buttons["camera-grid"].isSelected)
        app.buttons["camera-close"].tap()
        XCTAssertTrue(app.buttons["chats-camera"].waitForExistence(timeout: UIWait.standard), "Close did not close")

        app.terminate()
        MsgrLaunch.relaunch(app)
        CameraUITests.tapCamera(in: app)

        XCTAssertEqual(app.buttons["camera-flash"].label, "Flash Off", "Flash Off did not survive the relaunch")
        XCTAssertEqual(app.buttons["camera-grid"].label, "Hide grid", "the grid did not survive the relaunch")
        XCTAssertTrue(app.buttons["camera-grid"].isSelected)
    }
}
