import XCTest

/// MSGR-4.8-IOS: the Privacy screen against the Privacy artboard (design/msgr/Privacy.dc.html), reached from the
/// Settings tab on the DEBUG-only seeded launch (`-msgr-ui-test-keychain registered`, `-msgr-ui-test-chats empty`).
/// The registration lock is the UI-test stub, so nothing here reaches a server.
final class PrivacyUITests: XCTestCase {
    private static let sectionHeaders = [
        ("privacy-section-reach", "How people reach you"),
        ("privacy-section-messages", "Messages"),
        ("privacy-section-device", "This device"),
        ("privacy-section-account", "Account"),
    ]

    private static let rows = [
        ("privacy-row-username", "Username"),
        ("privacy-row-number-visibility", "Who can see my number"),
        ("privacy-row-find-by-number", "Who can find me by number"),
        ("privacy-row-read-receipts", "Read receipts"),
        ("privacy-row-typing-indicators", "Typing indicators"),
        ("privacy-row-link-previews", "Generate link previews"),
        ("privacy-row-default-timer", "Default timer for new chats"),
        ("privacy-row-stories", "Stories"),
        ("privacy-row-app-lock", "App lock"),
        ("privacy-row-block-screenshots", "Block screenshots"),
        ("privacy-row-relay-calls", "Always relay calls"),
        ("privacy-row-registration-lock", "Registration lock PIN"),
        ("privacy-row-linked-devices", "Linked devices"),
        ("privacy-row-secure-backups", "Secure backups"),
    ]

    override func setUp() {
        continueAfterFailure = false
    }

    // MARK: - AC1

    @MainActor
    func testFourSectionsAndFourteenRowsRenderInArtboardOrderAtLeast44PointsTall() {
        let app = Self.openPrivacy()

        // Each element is compared with the previous one's frame read AFTER any scroll `element` made, so a swipe
        // between the two cannot reorder them.
        var previous: XCUIElement?
        var headerIndex = 0
        var rowIndex = 0
        // MSGR-5.13-IOS: Messages gains Generate link previews.
        let sectionSizes = [3, 5, 3, 3]
        for (sectionIndex, size) in sectionSizes.enumerated() {
            let (headerID, headerLabel) = Self.sectionHeaders[sectionIndex]
            let header = Self.element(headerID, in: app)
            XCTAssertEqual(header.label, headerLabel, headerID)
            if let previous {
                XCTAssertGreaterThan(header.frame.minY, previous.frame.minY, "\(headerID) is out of order")
            }
            previous = header
            headerIndex += 1

            for _ in 0 ..< size {
                let (rowID, rowLabel) = Self.rows[rowIndex]
                let row = Self.element(rowID, in: app)
                XCTAssertEqual(row.label, rowLabel, rowID)
                if let previous {
                    XCTAssertGreaterThan(row.frame.minY, previous.frame.minY, "\(rowID) is out of order")
                }
                XCTAssertGreaterThanOrEqual(row.frame.height, 44, rowID)
                previous = row
                rowIndex += 1
            }
        }
        XCTAssertEqual(headerIndex, 4)
        XCTAssertEqual(rowIndex, 14)
    }

    // MARK: - Generate link previews (MSGR-5.13-IOS)

    /// The switch reads On on a fresh store and turning it off is stored (its value reads Off).
    @MainActor
    func testGenerateLinkPreviewsIsAStoredSwitchOnByDefault() {
        let app = Self.openPrivacy()
        let row = Self.element("privacy-row-link-previews", in: app)
        XCTAssertTrue(row.waitForExistence(timeout: UIWait.standard), "the Generate link previews row is missing")
        XCTAssertGreaterThanOrEqual(row.frame.height, 44)
        let toggle = app.switches["privacy-row-link-previews"].firstMatch
        let control = toggle.exists ? toggle : row
        XCTAssertEqual(control.value as? String, "1", "Generate link previews is not on by default")
        control.tap()
        let off = NSPredicate(format: "value == %@", "0")
        expectation(for: off, evaluatedWith: control)
        waitForExpectations(timeout: UIWait.standard)
    }

    @MainActor
    func testBackToChatsReturnsToSettings() {
        let app = Self.openPrivacy()

        let back = app.buttons["privacy-back"]
        XCTAssertEqual(back.label, "Back to chats")
        XCTAssertGreaterThanOrEqual(back.frame.height, 44)
        back.tap()

        XCTAssertTrue(
            app.staticTexts["title-settings"].waitForExistence(timeout: UIWait.standard),
            "Back did not pop Privacy"
        )
    }

    // MARK: - Who can find me by number (MSGR-2.9-IOS)

    @MainActor
    func testWhoCanFindMeByNumberIsInteractiveAndSeparateFromWhoCanSeeMyNumber() {
        let app = Self.openPrivacy()
        let row = Self.element("privacy-row-find-by-number", in: app)
        XCTAssertEqual(row.value as? String, "Choose…", "a fresh device must not guess the account’s choice")
        let seeNumber = Self.element("privacy-row-number-visibility", in: app).value as? String
        row.tap()

        let nobody = app.buttons["msgr-alert-find-by-number-nobody"].firstMatch
        XCTAssertTrue(nobody.waitForExistence(timeout: UIWait.standard), "the chooser never opened")
        nobody.tap()

        let changed = NSPredicate(format: "value == %@", "Nobody")
        expectation(for: changed, evaluatedWith: Self.element("privacy-row-find-by-number", in: app))
        waitForExpectations(timeout: UIWait.standard)
        XCTAssertEqual(
            Self.element("privacy-row-number-visibility", in: app).value as? String,
            seeNumber,
            "Who can see my number changed"
        )
    }

    @MainActor
    func testFindByNumberDialogKeepsCancelReachableAtTheLargestTextSize() {
        let app = Self.openPrivacy(extra: [
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
        ])
        let row = Self.element("privacy-row-find-by-number", in: app)
        row.tap()
        let choice = app.buttons["msgr-alert-find-by-number-nobody"].firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: UIWait.standard))
        let cancel = app.buttons["Cancel"].firstMatch
        if cancel.exists {
            XCTAssertTrue(cancel.isHittable)
        }
        app.cancelDialog()
        XCTAssertTrue(choice.waitForNonExistence(timeout: UIWait.standard))
        XCTAssertEqual(row.value as? String, "Choose…")
    }

    // MARK: - Default timer (MSGR-5.3-IOS)

    /// Default timer for new chats opens the same Disappearing messages list (Off selected on a fresh store); picking
    /// 1 week saves it and the row reads it after Back.
    @MainActor
    func testDefaultTimerOpensTheTimerListAndSavesThePick() {
        let app = Self.openPrivacy()
        let row = Self.element("privacy-row-default-timer", in: app)
        XCTAssertEqual(row.value as? String, "Off")
        row.tap()

        XCTAssertTrue(
            app.staticTexts["timer-title"].waitForExistence(timeout: UIWait.standard),
            "the Timer list never opened"
        )
        XCTAssertTrue(app.buttons["timer-option-off"].isSelected)
        XCTAssertEqual(app.buttons["timer-back"].label, "Back to privacy")
        app.buttons["timer-option-1-week"].tap()
        XCTAssertTrue(app.buttons["timer-option-1-week"].isSelected)

        app.buttons["timer-back"].tap()
        XCTAssertTrue(
            app.staticTexts["title-privacy"].waitForExistence(timeout: UIWait.standard),
            "Back did not return"
        )
        XCTAssertEqual(Self.element("privacy-row-default-timer", in: app).value as? String, "1 week")
    }

    // MARK: - App lock

    @MainActor
    func testALockedLaunchHidesTheChatsUntilUnlock() {
        let app = MsgrLaunch.app(arguments: [
            "-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "empty", "-msgr-ui-test-app-lock", "locked",
        ])

        // The UI-test authenticator refuses the evaluation the lock screen asks for on appear, so it stays up.
        let unlock = app.buttons["app-lock-unlock"]
        XCTAssertTrue(unlock.waitForExistence(timeout: 10), "the lock screen never appeared")
        XCTAssertFalse(app.staticTexts["title-chats"].exists, "the chat list is visible behind the lock")

        unlock.tap()
        XCTAssertTrue(app.staticTexts["title-chats"].waitForExistence(timeout: 10), "Unlock did not reveal the chats")
        XCTAssertFalse(app.buttons["app-lock-unlock"].exists)
    }

    // MARK: - Helpers

    @MainActor
    private static func openPrivacy(extra: [String] = []) -> XCUIApplication {
        let app = MsgrLaunch.app(arguments: [
            "-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "empty",
        ] + extra)
        XCTAssertTrue(app.staticTexts["title-chats"].waitForExistence(timeout: 10), "Chats never appeared")
        app.tabBars.buttons["tab-settings"].tap()
        let privacy = app.buttons["settings-row-privacy"]
        XCTAssertTrue(privacy.waitForExistence(timeout: UIWait.standard), "Privacy row never appeared")
        privacy.tap()
        XCTAssertTrue(
            app.staticTexts["title-privacy"].waitForExistence(timeout: UIWait.standard),
            "Privacy never opened"
        )
        XCTAssertTrue(
            element(rows[0].0, in: app).waitForExistence(timeout: UIWait.standard),
            "the Privacy rows never loaded"
        )
        return app
    }

    /// The element with `identifier`, whatever its type (headers are static texts, value rows buttons or plain
    /// elements, switch rows toggles); scrolled into view so its frame is on screen.
    @MainActor
    private static func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        let element = app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        if element.exists, !element.isHittable {
            app.swipeUp()
        }
        return element
    }
}
