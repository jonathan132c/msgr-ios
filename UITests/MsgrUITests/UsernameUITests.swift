import XCTest

/// MSGR-4.9-IOS: the Username screen against the Username artboard (design/msgr/Username.dc.html), reached from
/// Settings → Privacy → Username on the DEBUG-only seeded launch (`-msgr-ui-test-keychain registered`,
/// `-msgr-ui-test-chats empty`). The account is the Privacy fixture's rowan.42 and the username service is the UI-test
/// stub, so nothing here reaches a server. Each test launches afresh, so a changed preference never leaks.
final class UsernameUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    // MARK: - AC5

    /// Who can see my number starts at the seeded default, Nobody: everything renders, the warning included.
    @MainActor
    func testAConfirmedUsernameRendersTheCardFooterAndTheNobodyWarning() {
        let app = Self.openUsername()

        XCTAssertTrue(Self.element("username-qr", in: app).exists, "no QR code")
        XCTAssertEqual(Self.element("username-qr", in: app).label, "QR code for your username link")
        let link = app.staticTexts["username-link"]
        XCTAssertTrue(link.exists, "no link line")
        XCTAssertTrue(link.label.hasPrefix("https://"), link.label)
        XCTAssertTrue(link.label.hasSuffix("/u/rowan.42"), link.label)
        for identifier in ["username-share", "username-copy"] {
            let button = app.buttons[identifier]
            XCTAssertTrue(button.exists, identifier)
            XCTAssertTrue(button.isEnabled, identifier)
            XCTAssertGreaterThanOrEqual(button.frame.height, 44, identifier)
        }
        XCTAssertEqual(app.buttons["username-share"].label, "Share link")
        XCTAssertEqual(app.buttons["username-copy"].label, "Copy")
        XCTAssertTrue(Self.element("username-warning", in: app).exists, "the Nobody warning is missing")

        let reset = Self.element("username-reset", in: app)
        XCTAssertTrue(reset.exists, "no Reset link and QR code")
        XCTAssertEqual(reset.label, "Reset link and QR code")
        XCTAssertFalse(reset.isEnabled, "Reset link and QR code is enabled before MSGR-2.4-SERVER")
        XCTAssertEqual(Self.element("username-reset-footnote", in: app).label, "Coming with username links")
        let delete = Self.element("username-delete", in: app)
        XCTAssertTrue(delete.exists, "no Delete username")
        XCTAssertEqual(delete.label, "Delete username")
    }

    @MainActor
    func testTheWarningIsAbsentWhenTheNumberIsVisibleToEveryone() {
        let app = Self.openPrivacy()
        let visibility = Self.element("privacy-row-number-visibility", in: app)
        XCTAssertTrue(visibility.waitForExistence(timeout: UIWait.standard))
        visibility.tap()
        let everyone = app.buttons["Everyone"]
        XCTAssertTrue(everyone.waitForExistence(timeout: UIWait.standard), "the visibility picker never appeared")
        everyone.tap()
        XCTAssertTrue(
            Self.element("privacy-row-number-visibility", in: app).waitForValue("Everyone"),
            "Who can see my number did not change to Everyone"
        )

        Self.tapUsernameRow(in: app)

        XCTAssertTrue(app.staticTexts["username-link"].exists, "the confirmed username did not render")
        XCTAssertFalse(
            Self.element("username-warning", in: app).exists,
            "the warning shows while the number is visible"
        )
    }

    // MARK: - AC2

    @MainActor
    func testTooShortAndLeadingDigitNicknamesShowTheInlineError() {
        let app = Self.openUsername()
        let field = app.textFields["username-field"]
        XCTAssertTrue(field.exists, "no username field")
        XCTAssertEqual(field.value as? String, "rowan")
        XCTAssertEqual(app.staticTexts["username-suffix"].label, "Number .42")

        for refused in ["ab", "9abc"] {
            field.tap()
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 12))
            field.typeText(refused + "\n")

            let error = app.staticTexts["username-field-error"]
            XCTAssertTrue(error.waitForExistence(timeout: UIWait.standard), "\(refused) was not refused")
            XCTAssertEqual(error.label, "Use 3 to 32 letters, numbers or _, not starting with a number.", refused)
            XCTAssertFalse(app.buttons["username-confirm"].exists, "\(refused) was reserved")
        }
    }

    // MARK: - Delete and Back

    @MainActor
    func testDeleteAsksForConfirmation() {
        let app = Self.openUsername()
        let delete = Self.element("username-delete", in: app)
        XCTAssertTrue(Self.scrollFullyOnScreen(delete, in: app), "Delete username never scrolled fully on screen")
        delete.tap()

        XCTAssertTrue(
            app.staticTexts["Delete username?"].waitForExistence(timeout: UIWait.standard),
            "no confirmation dialog"
        )
        app.cancelDialog()
        XCTAssertTrue(
            app.staticTexts["Delete username?"].waitForNonExistence(timeout: UIWait.standard),
            "the dialog stayed open"
        )
        XCTAssertTrue(
            app.staticTexts["username-link"].waitForExistence(timeout: UIWait.standard),
            "Cancel deleted the username"
        )
    }

    @MainActor
    func testBackReturnsToPrivacy() {
        let app = Self.openUsername()

        let back = app.buttons["username-back"]
        XCTAssertEqual(back.label, "Back to privacy")
        XCTAssertGreaterThanOrEqual(back.frame.height, 44)
        back.tap()

        XCTAssertTrue(
            app.staticTexts["title-privacy"].waitForExistence(timeout: UIWait.standard),
            "Back did not pop Username"
        )
    }

    // MARK: - New message lookup

    /// Find looks the typed username up; the UI-test lookup finds nobody, so the sheet says so and stays open. (Here
    /// rather than in ChatListUITests, whose class body is at SwiftLint's length limit.)
    @MainActor
    func testNewMessageFindingAnUnknownUsernameSaysNoOneHasIt() {
        let app = Self.launch()
        app.buttons["chats-new-message"].tap()

        let field = app.textFields["new-message-username"]
        XCTAssertTrue(field.waitForExistence(timeout: UIWait.standard), "New message never opened")
        let find = app.buttons["new-message-find"]
        XCTAssertFalse(find.isEnabled, "Find is enabled with an empty field")
        field.tap()
        field.typeText("nobody.11")
        XCTAssertTrue(find.isEnabled)
        find.tap()

        let error = app.staticTexts["new-message-lookup-error"]
        XCTAssertTrue(error.waitForExistence(timeout: UIWait.standard), "the unknown username was not reported")
        XCTAssertEqual(error.label, "No one has that username")
        XCTAssertTrue(field.exists, "the sheet closed on an unknown username")
    }

    // MARK: - Helpers

    @MainActor
    private static func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "empty"]
        app.launch()
        XCTAssertTrue(app.staticTexts["title-chats"].waitForExistence(timeout: 10), "Chats never appeared")
        return app
    }

    @MainActor
    private static func openPrivacy() -> XCUIApplication {
        let app = launch()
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

    @MainActor
    private static func openUsername() -> XCUIApplication {
        let app = openPrivacy()
        tapUsernameRow(in: app)
        return app
    }

    @MainActor
    private static func tapUsernameRow(in app: XCUIApplication) {
        let row = app.buttons["privacy-row-username"]
        XCTAssertTrue(row.waitForExistence(timeout: UIWait.standard), "the Username row never loaded")
        XCTAssertEqual(row.value as? String, "rowan.42")
        row.tap()
        XCTAssertTrue(
            app.staticTexts["title-username"].waitForExistence(timeout: UIWait.standard),
            "Username never opened"
        )
    }

    /// Swipes the Username scroll view up (at most four times) until `element`'s whole frame is inside the
    /// window's safe area. `isHittable` is not enough: a button whose top few points peek above the bottom edge counts
    /// as hittable, and the tap then lands in the home-indicator zone and never reaches it.
    @MainActor
    private static func scrollFullyOnScreen(_ element: XCUIElement, in app: XCUIApplication) -> Bool {
        let maxSwipes = 4
        let window = app.windows.firstMatch.frame
        // The home-indicator zone at the bottom of a Face ID iPhone takes taps for the system gesture.
        let homeIndicatorZone: CGFloat = 34
        let visible = CGRect(
            x: window.minX, y: window.minY, width: window.width, height: window.height - homeIndicatorZone
        )
        for _ in 0 ..< maxSwipes where !visible.contains(element.frame) {
            app.scrollViews.firstMatch.swipeUp()
        }
        return visible.contains(element.frame)
    }

    /// The element with `identifier`, whatever its type.
    @MainActor
    private static func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }
}

@MainActor
private extension XCUIElement {
    /// Waits (bounded) until the element's accessibility value is `expected`, on the element's own value change.
    func waitForValue(_ expected: String, timeout: TimeInterval = UIWait.standard) -> Bool {
        let predicate = NSPredicate(format: "value == %@", expected)
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: self)
        return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
    }
}
