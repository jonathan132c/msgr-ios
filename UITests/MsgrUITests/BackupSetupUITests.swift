import XCTest

/// MSGR-9.3-IOS: secure-backup setup on the DEBUG-only seeded launch (`-msgr-ui-test-keychain registered`,
/// `-msgr-ui-test-chats empty`), whose recovery key is the contract vector (`aaas ea2e … kjth`), whose step 3 asks for
/// groups 1, 6, 11 and 16 (indexes 0, 5, 10, 15), and whose backup service never reaches a server
/// (`-msgr-ui-test-backups fail` refuses every enrollment).
final class BackupSetupUITests: XCTestCase {
    private static let groups = [
        "aaas", "ea2e", "awda", "qcaj", "bifs", "2diq", "b6ib", "cesv",
        "cskt", "nf22", "depb", "yha7", "d2ru", "aijc", "enuc", "kjth",
    ]

    override func setUp() {
        continueAfterFailure = false
    }

    /// AC4 + AC5: step 2 shows the artboard — the title, 16 mono groups, both tier cards, the exact copy, the checkbox
    /// and the footnote; Copy, Password manager and Print are there and hittable; Turn on backups is disabled until the
    /// acknowledgment is checked.
    @MainActor
    func testStepTwoShowsTheKeyAndGatesTurnOnBackupsOnTheAcknowledgment() {
        let app = Self.openSetup()
        XCTAssertEqual(app.staticTexts["backup-setup-step"].label, "Secure backups · step 2 of 3")
        XCTAssertEqual(app.staticTexts["backup-setup-title"].label, "Save your recovery key")
        XCTAssertEqual(
            app.staticTexts["backup-setup-explanation"].label,
            "This key was made on your phone and is the only way to open your backup. We never receive it and cannot "
                + "reset it."
        )
        XCTAssertEqual(app.staticTexts["backup-setup-key-label"].label, "Example key · 64 characters")
        for (index, group) in Self.groups.enumerated() {
            let cell = app.staticTexts["recovery-key-group-\(index)"]
            XCTAssertTrue(cell.exists, "group \(index) is missing")
            XCTAssertEqual(cell.value as? String, group)
        }
        XCTAssertFalse(app.staticTexts["recovery-key-group-16"].exists, "more than 16 groups")
        for button in ["backup-setup-copy", "backup-setup-password-manager", "backup-setup-print"] {
            let element = Self.element(button, in: app)
            XCTAssertTrue(element.isHittable, "\(button) is not reachable")
            XCTAssertGreaterThanOrEqual(element.frame.height, 44, button)
        }
        let free = Self.element("backup-setup-tier-free", in: app)
        XCTAssertTrue(free.label.contains("Free"))
        XCTAssertTrue(free.label.contains("Plus your last 45 days of media"))
        let paid = Self.element("backup-setup-tier-paid", in: app)
        XCTAssertTrue(paid.label.contains("US$1.99 a month"))
        XCTAssertTrue(paid.label.contains("Full history, up to 100 GB"))
        let acknowledge = Self.element("backup-setup-acknowledge", in: app)
        XCTAssertEqual(
            acknowledge.label,
            "I understand that if I lose this key, my backup is gone for good and nobody can recover it."
        )
        XCTAssertEqual(
            Self.element("backup-setup-footnote", in: app).label,
            "Daily over Wi-Fi. Turning backups off deletes the stored copy."
        )

        let turnOn = Self.element("backup-setup-turn-on", in: app)
        XCTAssertFalse(turnOn.isEnabled, "Turn on backups is enabled before the acknowledgment")
        acknowledge.tap()
        XCTAssertTrue(Self.wait(turnOn, "isEnabled == true"), "the acknowledgment did not enable Turn on backups")
        acknowledge.tap()
        XCTAssertTrue(Self.wait(turnOn, "isEnabled == false"), "unchecking did not disable it again")
    }

    /// AC4 + AC6: step 3 refuses a wrong group, accepts the four asked groups, and the Privacy row then reads Pending
    /// first backup — never On.
    @MainActor
    func testStepThreeNeedsTheFourAskedGroupsThenPrivacyReadsPendingFirstBackup() {
        let app = Self.openSetup()
        Self.continueToConfirmation(in: app)
        XCTAssertEqual(app.staticTexts["backup-setup-confirm-label-0"].label, "Group 1")
        XCTAssertEqual(app.staticTexts["backup-setup-confirm-label-3"].label, "Group 16")

        Self.type(["AAAS", "2diq", "depb", "zzzz"], in: app)
        app.buttons["backup-setup-confirm"].tap()
        XCTAssertTrue(
            app.staticTexts["backup-setup-failure"].waitForExistence(timeout: 5),
            "a wrong group was not refused"
        )
        XCTAssertEqual(app.staticTexts["backup-setup-step"].label, "Secure backups · step 3 of 3")

        Self.clearAndType("kjth", into: app.textFields["backup-setup-confirm-field-3"])
        app.buttons["backup-setup-confirm"].tap()
        let done = app.buttons["backup-setup-done"]
        XCTAssertTrue(done.waitForExistence(timeout: 5), "the four asked groups did not finish setup")
        done.tap()

        XCTAssertTrue(app.staticTexts["title-privacy"].waitForExistence(timeout: 5), "Done did not return to Privacy")
        let row = Self.element("privacy-row-secure-backups", in: app)
        XCTAssertTrue(Self.wait(row, "value == 'Pending first backup'"), "the row did not read Pending first backup")
    }

    /// AC6: a refused registration does not report backups enabled.
    @MainActor
    func testARefusedRegistrationLeavesThePrivacyRowOff() {
        let app = Self.openSetup(extraArguments: ["-msgr-ui-test-backups", "fail"])
        Self.continueToConfirmation(in: app)
        Self.type(["aaas", "2diq", "depb", "kjth"], in: app)
        app.buttons["backup-setup-confirm"].tap()
        XCTAssertTrue(app.staticTexts["backup-setup-failure"].waitForExistence(timeout: 5), "no failure shown")
        XCTAssertFalse(app.buttons["backup-setup-done"].exists)

        app.buttons["backup-setup-back"].tap()
        app.buttons["backup-setup-back"].tap()
        XCTAssertTrue(app.staticTexts["title-privacy"].waitForExistence(timeout: 5), "Back did not return to Privacy")
        XCTAssertTrue(Self.wait(Self.element("privacy-row-secure-backups", in: app), "value == 'Off'"))
    }

    // MARK: - Helpers

    @MainActor
    private static func openSetup(extraArguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "empty"]
        app.launchArguments += extraArguments
        app.launch()
        XCTAssertTrue(app.staticTexts["title-chats"].waitForExistence(timeout: 10), "Chats never appeared")
        app.tabBars.buttons["tab-settings"].tap()
        let privacy = app.buttons["settings-row-privacy"]
        XCTAssertTrue(privacy.waitForExistence(timeout: 5), "Privacy row never appeared")
        privacy.tap()
        XCTAssertTrue(app.staticTexts["title-privacy"].waitForExistence(timeout: 5), "Privacy never opened")
        let row = element("privacy-row-secure-backups", in: app)
        XCTAssertTrue(wait(row, "value == 'Off'"), "Secure backups did not start Off")
        // Secure backups is Privacy's last row: unscrolled on an iPhone 15 it sits under the home indicator, where a
        // tap is taken by the system gesture and never reaches the row (it still reads hittable). Scroll to the end
        // first so the tap lands on the row.
        app.swipeUp()
        row.tap()
        let next = app.buttons["backup-setup-continue"]
        XCTAssertTrue(next.waitForExistence(timeout: 5), "setup never opened")
        XCTAssertEqual(app.staticTexts["backup-setup-step"].label, "Secure backups · step 1 of 3")
        next.tap()
        XCTAssertTrue(app.staticTexts["recovery-key-group-0"].waitForExistence(timeout: 5), "the key never showed")
        return app
    }

    @MainActor
    private static func continueToConfirmation(in app: XCUIApplication) {
        element("backup-setup-acknowledge", in: app).tap()
        let turnOn = element("backup-setup-turn-on", in: app)
        XCTAssertTrue(wait(turnOn, "isEnabled == true"))
        turnOn.tap()
        XCTAssertTrue(
            app.textFields["backup-setup-confirm-field-0"].waitForExistence(timeout: 5),
            "step 3 never opened"
        )
    }

    @MainActor
    private static func type(_ values: [String], in app: XCUIApplication) {
        for (position, value) in values.enumerated() {
            let field = app.textFields["backup-setup-confirm-field-\(position)"]
            field.tap()
            // Return ends editing, so the keyboard never covers Confirm and turn on.
            field.typeText(value + "\n")
        }
    }

    @MainActor
    private static func clearAndType(_ value: String, into field: XCUIElement) {
        field.tap()
        let current = field.value as? String ?? ""
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count))
        field.typeText(value + "\n")
    }

    /// Waits (bounded, on the element's own state) until `format` holds for `element`.
    @MainActor
    private static func wait(_ element: XCUIElement, _ format: String) -> Bool {
        XCTWaiter().wait(
            for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: format), object: element)],
            timeout: 5
        ) == .completed
    }

    /// The element with `identifier`, whatever its type, waited for and scrolled into view (at most three swipes).
    @MainActor
    private static func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        let element = app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        guard element.waitForExistence(timeout: 5) else { return element }
        var swipes = 0
        while !element.isHittable, swipes < 3 {
            app.swipeUp()
            swipes += 1
        }
        return element
    }
}
