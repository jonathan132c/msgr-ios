import XCTest

/// MSGR-20.5-IOS AC1: the Privacy screen's In-app sounds switch on the DEBUG-only seeded launch
/// (`-msgr-ui-test-keychain registered`, `-msgr-ui-test-chats empty`), its throwaway store pinned with
/// `-msgr-ui-test-store <uuid>` so a relaunch reads what was stored. A fresh store starts On; turned Off, it is still
/// Off after the app is terminated and launched again. No server is reachable; every wait is on the element itself.
final class InAppSoundsUITests: XCTestCase {
    private static let identifier = "privacy-row-in-app-sounds"
    private static let footerIdentifier = "privacy-row-in-app-sounds-footer"
    private static let footer = "Play a sound for messages you send and receive while the app is open"

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testTheToggleDefaultsOnAndStaysOffAfterRelaunch() {
        let store = UUID().uuidString
        let app = Self.openPrivacy(store: store)

        let control = Self.toggle(in: app)
        XCTAssertEqual(control.label, "In-app sounds")
        XCTAssertGreaterThanOrEqual(control.frame.height, 44, "the In-app sounds row is under 44 pt")
        XCTAssertEqual(control.value as? String, "1", "a fresh install must start with In-app sounds on")
        let footer = Self.element(Self.footerIdentifier, in: app)
        XCTAssertTrue(footer.waitForExistence(timeout: UIWait.standard), "the In-app sounds footer is missing")
        XCTAssertEqual(footer.label, Self.footer)
        XCTAssertGreaterThan(footer.frame.minY, control.frame.minY, "the footer is not under its switch")

        control.tap()
        expectation(for: NSPredicate(format: "value == %@", "0"), evaluatedWith: control)
        waitForExpectations(timeout: UIWait.standard)

        app.terminate()
        let relaunched = Self.openPrivacy(store: store)
        let afterRelaunch = Self.toggle(in: relaunched)
        expectation(for: NSPredicate(format: "value == %@", "0"), evaluatedWith: afterRelaunch)
        waitForExpectations(timeout: UIWait.standard)
    }

    // MARK: - Helpers

    @MainActor
    private static func openPrivacy(store: String) -> XCUIApplication {
        let app = MsgrLaunch.app(arguments: [
            "-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "empty", "-msgr-ui-test-store", store,
        ])
        XCTAssertTrue(app.staticTexts["title-chats"].waitForExistence(timeout: 10), "Chats never appeared")
        app.tabBars.buttons["tab-settings"].tap()
        let privacy = app.buttons["settings-row-privacy"]
        XCTAssertTrue(privacy.waitForExistence(timeout: UIWait.standard), "Privacy row never appeared")
        privacy.tap()
        XCTAssertTrue(
            app.staticTexts["title-privacy"].waitForExistence(timeout: UIWait.standard),
            "Privacy never opened"
        )
        return app
    }

    /// The switch (a toggle where XCTest reports one, else the row element carrying its value), on screen.
    @MainActor
    private static func toggle(in app: XCUIApplication) -> XCUIElement {
        let row = element(identifier, in: app)
        XCTAssertTrue(row.waitForExistence(timeout: UIWait.standard), "the In-app sounds row is missing")
        let toggle = app.switches[identifier].firstMatch
        return toggle.exists ? toggle : row
    }

    /// The element with `identifier`, whatever its type; scrolled into view so its frame is on screen.
    @MainActor
    private static func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        let element = app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        if element.waitForExistence(timeout: UIWait.standard), !element.isHittable {
            app.swipeUp()
        }
        return element
    }
}
