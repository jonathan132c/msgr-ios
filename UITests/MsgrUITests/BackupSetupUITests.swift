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
            app.staticTexts["backup-setup-failure"].waitForExistence(timeout: UIWait.standard),
            "a wrong group was not refused"
        )
        XCTAssertEqual(app.staticTexts["backup-setup-step"].label, "Secure backups · step 3 of 3")

        Self.clearAndType("kjth", into: app.textFields["backup-setup-confirm-field-3"])
        app.buttons["backup-setup-confirm"].tap()
        let done = app.buttons["backup-setup-done"]
        XCTAssertTrue(done.waitForExistence(timeout: UIWait.standard), "the four asked groups did not finish setup")
        done.tap()

        XCTAssertTrue(
            app.staticTexts["title-privacy"].waitForExistence(timeout: UIWait.standard),
            "Done did not return to Privacy"
        )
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
        XCTAssertTrue(
            app.staticTexts["backup-setup-failure"].waitForExistence(timeout: UIWait.standard),
            "no failure shown"
        )
        XCTAssertFalse(app.buttons["backup-setup-done"].exists)

        app.buttons["backup-setup-back"].tap()
        app.buttons["backup-setup-back"].tap()
        XCTAssertTrue(
            app.staticTexts["title-privacy"].waitForExistence(timeout: UIWait.standard),
            "Back did not return to Privacy"
        )
        XCTAssertTrue(Self.wait(Self.element("privacy-row-secure-backups", in: app), "value == 'Off'"))
    }

    /// MSGR-17.4-IOS AC3: run 40298473262's failure made deterministic. There the first tap on the acknowledgment was
    /// synthesized but the box never received it, so it stayed "Not checked" and Turn on backups never enabled. Here
    /// the first tap is dropped on purpose (the injected `tap` does nothing the first time); every later tap is real.
    /// Against the pre-fix helper, which tapped once and waited only on Turn on backups, this fails at
    /// `continueToConfirmation`'s "Turn on backups never enabled"; with `check(_:tap:)` it reaches step 3.
    @MainActor
    func testALostAcknowledgmentTapStillReachesStepThree() {
        let app = Self.openSetup()
        var taps = 0
        Self.continueToConfirmation(in: app) { acknowledge in
            taps += 1
            if taps > 1 {
                acknowledge.tap()
            }
        }
        XCTAssertEqual(taps, 2, "the lost tap was not repeated exactly once")
        XCTAssertEqual(app.staticTexts["backup-setup-step"].label, "Secure backups · step 3 of 3")
    }

    // MARK: - Helpers

    /// Launches the seeded registered app and opens Privacy (`extraArguments` added to the launch). Shared with
    /// `BackupNowUITests`.
    @MainActor
    static func openPrivacy(extraArguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "empty"]
        app.launchArguments += extraArguments
        app.launch()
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

    @MainActor
    private static func openSetup(extraArguments: [String] = []) -> XCUIApplication {
        let app = openPrivacy(extraArguments: extraArguments)
        let row = element("privacy-row-secure-backups", in: app)
        XCTAssertTrue(wait(row, "value == 'Off'"), "Secure backups did not start Off")
        // Secure backups is Privacy's last row: unscrolled on an iPhone 15 it sits under the home indicator, where a
        // tap is taken by the system gesture and never reaches the row (it still reads hittable). Scroll to the end
        // first so the tap lands on the row.
        app.swipeUp()
        row.tap()
        let next = app.buttons["backup-setup-continue"]
        XCTAssertTrue(next.waitForExistence(timeout: UIWait.standard), "setup never opened")
        XCTAssertEqual(app.staticTexts["backup-setup-step"].label, "Secure backups · step 1 of 3")
        next.tap()
        XCTAssertTrue(
            app.staticTexts["recovery-key-group-0"].waitForExistence(timeout: UIWait.standard),
            "the key never showed"
        )
        return app
    }

    /// `tap` is how the acknowledgment is tapped: the real tap by default; the AC3 regression injects a lost one.
    @MainActor
    private static func continueToConfirmation(
        in app: XCUIApplication,
        tap: @MainActor (XCUIElement) -> Void = { $0.tap() }
    ) {
        check(element("backup-setup-acknowledge", in: app), tap: tap)
        let turnOn = element("backup-setup-turn-on", in: app)
        XCTAssertTrue(wait(turnOn, "isEnabled == true"), "Turn on backups never enabled")
        turnOn.tap()
        XCTAssertTrue(
            app.textFields["backup-setup-confirm-field-0"].waitForExistence(timeout: UIWait.standard),
            "step 3 never opened"
        )
    }

    /// Checks the acknowledgment and waits on ITS OWN state ("Checked"), not only on Turn on backups downstream.
    /// MSGR-17.4-IOS: in TestFlight run 40298473262 the first UI test of a cold simulator run lost this one tap — the
    /// event was synthesized and the app went idle, but the box stayed "Not checked", so Turn on backups never enabled
    /// (the same commit passed the night before, run 40179474526). A tap the box demonstrably did not receive is
    /// repeated once; a box that never reads Checked still fails here, and the caller still asserts the gate.
    /// `testALostAcknowledgmentTapStillReachesStepThree` pins that repeat with an injected lost tap.
    @MainActor
    private static func check(_ acknowledge: XCUIElement, tap: @MainActor (XCUIElement) -> Void) {
        for attempt in 1 ... 2 {
            XCTAssertEqual(acknowledge.value as? String, "Not checked", "attempt \(attempt) found the box already set")
            tap(acknowledge)
            if wait(acknowledge, "value == 'Checked'") {
                return
            }
        }
        XCTFail("the acknowledgment never read Checked")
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

    /// Waits (bounded, on the element's own state) until `format` holds for `element`. Bounded at 15 s, not 5: the gate
    /// runs three simulator clones in parallel, and on a loaded host "Turn on backups never enabled" fired at 5 s. The
    /// same build then passed on its own.
    @MainActor
    static func wait(_ element: XCUIElement, _ format: String) -> Bool {
        XCTWaiter().wait(
            for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: format), object: element)],
            timeout: 15
        ) == .completed
    }

    /// The element with `identifier`, whatever its type, waited for and scrolled into view (at most three swipes).
    @MainActor
    static func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        let element = app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        guard element.waitForExistence(timeout: UIWait.standard) else { return element }
        var swipes = 0
        while !element.isHittable, swipes < 3 {
            app.swipeUp()
            swipes += 1
        }
        return element
    }
}
