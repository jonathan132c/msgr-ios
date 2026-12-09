import XCTest

/// MSGR-32.2-IOS AC1, the iPad UI pass (`make uitest-ipad`): a fresh install on an iPad simulator shows the link screen
/// with a QR — "Link this iPad to your phone", "Waiting for your phone" — and no registration screen is reachable, not
/// even after Show a new code or a relaunch. The provisioning server is the shell's DEBUG in-process stub (fixed
/// addresses, no network). The QR card sits beside the steps at regular width (measured, not just present).
///
/// On an iPhone destination an unregistered install registers by design (RegistrationUITests covers it), so the suite
/// skips there. The device check lives only in this test target.
final class IPadLinkUITests: XCTestCase {
    private static let registrationIdentifiers = [
        "registration-number-field",
        "registration-continue",
        "registration-country",
    ]

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testAFreshIPadShowsTheLinkScreenWithAQRAndNoRegistration() throws {
        let app = try Self.freshPadApp()

        let screen = element(in: app, "device-link-screen")
        XCTAssertTrue(screen.waitForExistence(timeout: UIWait.standard), "the link screen never appeared")
        let qr = element(in: app, "device-link-qr")
        XCTAssertTrue(qr.waitForExistence(timeout: UIWait.standard), "no QR on the link screen")
        XCTAssertEqual(app.staticTexts["title-device-link"].label, "Link this iPad to your phone")
        let status = element(in: app, "device-link-status")
        wait(until: "the QR is waiting for the phone", status, matches: "label == 'Waiting for your phone'")
        assertNoRegistration(in: app)

        // Measured layout: at regular width the QR card is to the right of the steps column.
        let steps = element(in: app, "device-link-steps")
        let card = element(in: app, "device-link-card")
        XCTAssertTrue(steps.exists && card.exists)
        XCTAssertGreaterThanOrEqual(card.frame.minX, steps.frame.maxX, "the QR card is not beside the steps")
        XCTAssertGreaterThan(qr.frame.width, 100, "the QR plate collapsed")

        let newCode = element(in: app, "device-link-new-code")
        XCTAssertGreaterThanOrEqual(newCode.frame.height, 44, "Show a new code is under the 44 pt target")
        newCode.tap()
        wait(until: "a new code is waiting", status, matches: "label == 'Waiting for your phone'")
        XCTAssertTrue(qr.exists)
        assertNoRegistration(in: app)

        app.terminate()
        let relaunched = MsgrLaunch.app(arguments: ["-msgr-ui-test-keychain", "empty"])
        XCTAssertTrue(
            element(in: relaunched, "device-link-screen").waitForExistence(timeout: UIWait.standard),
            "a relaunch of the unlinked iPad does not show the link screen again"
        )
        assertNoRegistration(in: relaunched)
    }

    @MainActor
    private func assertNoRegistration(in app: XCUIApplication, line: UInt = #line) {
        for identifier in Self.registrationIdentifiers {
            XCTAssertFalse(element(in: app, identifier).exists, "\(identifier) is reachable on an iPad", line: line)
        }
        XCTAssertFalse(app.tabBars.firstMatch.exists, "the tabs show before linking", line: line)
    }

    /// The unregistered launch, on an iPad destination only (skipped before launching anywhere else).
    @MainActor
    private static func freshPadApp() throws -> XCUIApplication {
        try XCTSkipUnless(
            UIDevice.current.userInterfaceIdiom == .pad,
            "an unregistered iPad links; an iPhone registers (RegistrationUITests)"
        )
        return MsgrLaunch.app(arguments: ["-msgr-ui-test-keychain", "empty"])
    }

    @MainActor
    private func element(in app: XCUIApplication, _ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    @MainActor
    private func wait(until description: String, _ element: XCUIElement, matches format: String) {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: format), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: UIWait.standard), .completed, description)
    }
}
