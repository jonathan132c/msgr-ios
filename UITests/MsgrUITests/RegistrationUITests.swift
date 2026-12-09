import XCTest

/// AC4: launched with an empty (in-memory, DEBUG-only) keychain the app shows registration; the number field formats
/// as typed, is labelled "Phone number" for VoiceOver (the sample stays the visible prompt), and Continue stays
/// disabled until the text is a valid E.164 number. Nothing here reaches a server.
final class RegistrationUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testSwissNumberEnablesContinueWhenTypedInInternationalFormat() {
        let app = MsgrLaunch.app(arguments: ["-msgr-ui-test-keychain", "empty"])

        let field = app.textFields["registration-number-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        let continueButton = app.buttons["registration-continue"]
        field.tap()
        field.typeText("+4179123456")
        XCTAssertFalse(continueButton.isEnabled)
        field.typeText("7")
        XCTAssertEqual(field.value as? String, "+41 791 234 567")
        XCTAssertEqual(app.buttons["registration-country"].label, "Country code")
        XCTAssertTrue(continueButton.isEnabled)
    }

    @MainActor
    func testSwitzerlandPickerSelectionPreservesNationalDigitsAndEnablesContinue() {
        let app = MsgrLaunch.app(arguments: ["-msgr-ui-test-keychain", "empty"])

        let field = app.textFields["registration-number-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("+1791234567")
        XCTAssertFalse(app.buttons["registration-continue"].isEnabled)
        app.buttons["registration-country"].tap()
        let switzerland = app.buttons["Switzerland +41"]
        XCTAssertTrue(switzerland.waitForExistence(timeout: UIWait.standard))
        switzerland.tap()
        let formatted = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", "+41 791 234 567"), object: field
        )
        XCTAssertEqual(XCTWaiter.wait(for: [formatted], timeout: UIWait.standard), .completed)
        XCTAssertTrue(app.buttons["registration-continue"].isEnabled)
    }

    @MainActor
    func testUnreadableExistingAccountRecoversOnForegroundWithoutRelaunchOrRegistration() {
        let app = MsgrLaunch.app(arguments: [
            "-msgr-ui-test-keychain", "locked-registered", "-msgr-ui-test-chats", "artboard",
        ])

        XCTAssertTrue(app.staticTexts["Unlock to open msgr"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["launch-retry"].exists)
        // AX subtracts fractional screen coordinates; tolerate roundoff far below a physical pixel.
        XCTAssertGreaterThanOrEqual(app.buttons["launch-retry"].frame.height + 1e-9, 44)
        XCTAssertFalse(
            app.textFields["registration-number-field"].exists,
            "Unreadable credentials must never offer replacement registration"
        )
        app.buttons["launch-retry"].tap()
        XCTAssertTrue(app.buttons["launch-retry"].exists, "A read that still fails must keep waiting")

        XCUIDevice.shared.press(.home)
        app.activate()

        XCTAssertTrue(
            app.tabBars.firstMatch.waitForExistence(timeout: 10),
            "The real foreground event must restore the same account without terminating the app"
        )
        XCTAssertFalse(app.textFields["registration-number-field"].exists)
        XCTAssertFalse(app.buttons["launch-retry"].exists)
        XCTAssertTrue(
            app.staticTexts["Mara Okafor"].firstMatch.waitForExistence(timeout: 10),
            "The existing seeded conversation must survive recovery"
        )
        // A second transition cannot replace the restored account or take it back to registration.
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(app.textFields["registration-number-field"].exists)
    }

    /// MSGR-32.2-IOS AC1: a fresh iPhone install registers as before — never the iPad's link screen.
    @MainActor
    func testAFreshIPhoneInstallShowsRegistrationAndNoLinkScreen() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "an unregistered iPad links (IPadLinkUITests)")
        let app = MsgrLaunch.app(arguments: ["-msgr-ui-test-keychain", "empty"])

        XCTAssertTrue(app.textFields["registration-number-field"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["registration-continue"].exists)
        for identifier in ["device-link-screen", "device-link-qr"] {
            XCTAssertFalse(
                app.descendants(matching: .any).matching(identifier: identifier).firstMatch.exists,
                "\(identifier) shows on an iPhone"
            )
        }
    }

    @MainActor
    func testContinueStaysDisabledUntilTheNumberIsValidAndTheFieldShowsItFormatted() {
        let app = MsgrLaunch.app(arguments: ["-msgr-ui-test-keychain", "empty"])

        let field = app.textFields["registration-number-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 10), "number field never appeared")
        XCTAssertFalse(app.tabBars.firstMatch.exists, "the tabs must not show before registration")
        let continueButton = app.buttons["registration-continue"]
        XCTAssertTrue(continueButton.exists)
        XCTAssertFalse(continueButton.isEnabled)
        // VoiceOver reads the field's title: a description, not the sample value, which stays the visible prompt.
        XCTAssertEqual(field.label, "Phone number")
        XCTAssertEqual(field.placeholderValue, "+1 (555) 010-1234")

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
