import XCTest

/// AC4: launched with an empty (in-memory, DEBUG-only) keychain the app shows registration; the number field formats
/// as typed and Continue stays disabled until the text is a valid E.164 number. Nothing here reaches a server.
final class RegistrationUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testContinueStaysDisabledUntilTheNumberIsValidAndTheFieldShowsItFormatted() {
        let app = XCUIApplication()
        app.launchArguments += ["-msgr-ui-test-keychain", "empty"]
        app.launch()

        let field = app.textFields["registration-number-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 10), "number field never appeared")
        XCTAssertFalse(app.tabBars.firstMatch.exists, "the tabs must not show before registration")
        let continueButton = app.buttons["registration-continue"]
        XCTAssertTrue(continueButton.exists)
        XCTAssertFalse(continueButton.isEnabled)

        field.tap()
        field.typeText("+1 (555) 010")

        XCTAssertEqual(field.value as? String, "+1 (555) 010")
        XCTAssertFalse(continueButton.isEnabled, "+1 (555) 010 is not yet a valid E.164 number")

        field.typeText("1234")

        XCTAssertEqual(field.value as? String, "+1 (555) 010-1234")
        XCTAssertTrue(continueButton.isEnabled)
        XCTAssertGreaterThanOrEqual(continueButton.frame.height, 44)
    }
}
