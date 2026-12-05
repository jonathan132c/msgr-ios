import XCTest

/// MSGR-31.12-IOS: QR codes in the camera. The simulator has no camera, so each launch feeds the fixture frame source
/// ONE QR image of a scripted code (`-msgr-ui-test-camera qr-*`, UITestLaunchMode+CameraQR.swift), which it decodes
/// with Core Image (UITestCameraQRFrame); the production model, classifier, chip, actions and destination screens are
/// all real.
final class CameraQRUITests: XCTestCase {
    /// AC1: the chip shows within 1 s of the camera's first frame (the fixture decodes its QR image as the session
    /// starts).
    private static let chipArrival: TimeInterval = 1

    override func setUp() {
        continueAfterFailure = false
    }

    // MARK: AC1

    /// A desktop link code: "Link this desktop", whose tap opens the "Link this device?" confirmation — and nothing
    /// links until Link is tapped there.
    @MainActor
    func testADesktopLinkCodeOpensTheLinkConfirmation() {
        let app = CameraUITests.openCamera(fixture: "qr-link")
        let chip = Self.chip(in: app, label: "Link this desktop")

        chip.tap()

        XCTAssertTrue(
            app.buttons["linked-devices-link-confirm"].waitForExistence(timeout: UIWait.standard),
            "the chip did not open the link confirmation"
        )
        XCTAssertTrue(app.staticTexts["Link this device?"].exists, "the confirmation's title is missing")
        XCTAssertTrue(app.buttons["linked-devices-link-cancel"].exists)
    }

    /// A username link: "Add Mara Okafor", whose tap only asks "Add Mara Okafor?" (MSGR-11.218-IOS: nothing is looked
    /// up or created before Add); Add opens her contact profile with Message.
    @MainActor
    func testAUsernameLinkOpensTheContactProfileWithMessage() {
        let app = CameraUITests.openCamera(fixture: "qr-username")
        let chip = Self.chip(in: app, label: "Add Mara Okafor")

        chip.tap()

        let add = app.buttons["camera-qr-confirm-add"]
        XCTAssertTrue(add.waitForExistence(timeout: UIWait.standard), "the chip did not ask before adding")
        XCTAssertEqual(CameraUITests.element("camera-qr-confirm-title", in: app).label, "Add Mara Okafor?")
        XCTAssertFalse(app.buttons["contact-profile-message"].exists, "the profile opened before Add")
        add.tap()

        let message = app.buttons["contact-profile-message"]
        XCTAssertTrue(message.waitForExistence(timeout: UIWait.standard), "the chip did not open the contact profile")
        XCTAssertEqual(message.label, "Message")
        XCTAssertEqual(CameraUITests.element("contact-profile-name", in: app).label, "Mara Okafor")
    }

    /// A group invite link: "Join Tenants Union", whose tap opens the group preview with Join.
    @MainActor
    func testAGroupInviteOpensThePreviewWithJoin() {
        let app = CameraUITests.openCamera(fixture: "qr-group")
        let chip = Self.chip(in: app, label: "Join Tenants Union")

        chip.tap()

        let join = app.buttons["group-invite-join"]
        XCTAssertTrue(join.waitForExistence(timeout: UIWait.standard), "the chip did not open the group preview")
        XCTAssertEqual(join.label, "Join")
        XCTAssertEqual(CameraUITests.element("group-invite-name", in: app).label, "Tenants Union")
    }

    // MARK: AC4

    /// An expired group invite: the server has no lookup route, so the 410 is only seen once Join is tapped — then the
    /// preview says "This invite has expired" and Join is gone for good.
    @MainActor
    func testAnExpiredGroupInviteSaysSoAndOffersNoJoin() {
        let app = CameraUITests.openCamera(fixture: "qr-group-expired")
        let chip = Self.chip(in: app, label: "Join Tenants Union")

        chip.tap()

        let join = app.buttons["group-invite-join"]
        XCTAssertTrue(join.waitForExistence(timeout: UIWait.standard), "the chip did not open the group preview")
        join.tap()

        let expired = CameraUITests.element("group-invite-expired", in: app)
        XCTAssertTrue(expired.waitForExistence(timeout: UIWait.standard), "the expired invite never said so")
        XCTAssertEqual(expired.label, "This invite has expired")
        XCTAssertFalse(app.buttons["group-invite-join"].exists, "an expired invite still offers Join")
    }

    /// A safety number code: "Verify safety number", whose tap runs the comparison and shows the match result.
    @MainActor
    func testASafetyNumberCodeShowsTheMatchResult() {
        let app = CameraUITests.openCamera(fixture: "qr-safety")
        let chip = Self.chip(in: app, label: "Verify safety number")

        chip.tap()

        let result = CameraUITests.element("camera-qr-safety-match", in: app)
        XCTAssertTrue(result.waitForExistence(timeout: UIWait.standard), "the comparison's result never showed")
        XCTAssertEqual(result.label, "Safety numbers match")
    }

    /// MSGR-11.218-IOS: while a tap's lookup is in flight (a comparison that never answers here) the chip says so —
    /// disabled, value "Opening" — instead of silently ignoring further taps.
    @MainActor
    func testAChipTapInFlightShowsTheChipAsOpening() {
        let app = CameraUITests.openCamera(fixture: "qr-safety-pending")
        let chip = Self.chip(in: app, label: "Verify safety number")

        chip.tap()

        let opening = NSPredicate(format: "value == %@ AND isEnabled == false", "Opening")
        expectation(for: opening, evaluatedWith: chip)
        waitForExpectations(timeout: UIWait.standard)
    }

    /// The chip is centred above the zoom pills, never over them (measured frames).
    @MainActor
    func testTheChipSitsCentredAboveTheZoomPills() {
        let app = CameraUITests.openCamera(fixture: "qr-link")
        let chip = Self.chip(in: app, label: "Link this desktop")
        let pill = app.buttons["camera-zoom-1"]
        XCTAssertTrue(pill.exists)

        XCTAssertLessThanOrEqual(chip.frame.maxY, pill.frame.minY, "the chip overlaps the zoom pills")
        XCTAssertEqual(chip.frame.midX, app.frame.midX, accuracy: 1, "the chip is not centred")
        XCTAssertGreaterThanOrEqual(chip.frame.height, 44 - 0.001, "the chip is shorter than 44 pt")
    }

    // MARK: AC3 (end to end; the no-open / no-request proof is CameraQRClassifierTests)

    /// Any other code shows its text with Copy only: the chip is not a button that opens it.
    @MainActor
    func testAnyOtherCodeShowsItsTextWithCopyOnly() {
        let app = CameraUITests.openCamera(fixture: "qr-url")
        let text = CameraUITests.element("camera-qr-text", in: app)
        XCTAssertTrue(text.waitForExistence(timeout: Self.chipArrival), "the code's text never showed")
        XCTAssertEqual(text.label, "https://example.com/x")
        XCTAssertTrue(app.buttons["camera-qr-copy"].exists, "no Copy beside the code's text")
        XCTAssertFalse(app.buttons["camera-qr-chip"].exists, "a non-msgr code's chip is a button")
    }

    // MARK: AC5

    /// With the chip showing, the shutter still takes a photo and review opens with it (the fixture's 30 × 40 image).
    @MainActor
    func testTheShutterTakesAPhotoWhileTheChipShows() {
        let app = CameraUITests.openCamera(fixture: "qr-url")
        XCTAssertTrue(
            CameraUITests.element("camera-qr-text", in: app).waitForExistence(timeout: Self.chipArrival),
            "the chip never showed"
        )

        app.buttons["camera-shutter"].tap()

        let image = CameraUITests.element("camera-review-image", in: app)
        XCTAssertTrue(image.waitForExistence(timeout: UIWait.standard), "the review never opened with the chip up")
        XCTAssertEqual(image.value as? String, "30×40", "the review does not hold the captured photo")
    }

    /// The chip button with `label`, asserted within `chipArrival` of the camera opening.
    @MainActor
    private static func chip(in app: XCUIApplication, label: String) -> XCUIElement {
        let chip = app.buttons["camera-qr-chip"]
        XCTAssertTrue(chip.waitForExistence(timeout: chipArrival), "no chip within 1 s of the first frame")
        XCTAssertEqual(chip.label, label)
        return chip
    }
}
