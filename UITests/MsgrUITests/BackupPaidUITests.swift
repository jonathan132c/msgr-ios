import XCTest

/// Real production factories/coordinator, with persistent SQLCipher, encrypted media, dedicated Keychain and
/// signature/length verifying object stub. These are separate from the older scripted BackupRuns proofs.
final class BackupPaidUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    private func open(mode: String) -> XCUIApplication {
        let app = BackupSetupUITests.openPrivacy(extraArguments: [
            "-msgr-ui-test-store", UUID().uuidString.lowercased(), "-msgr-ui-test-paid-backups", mode,
        ])
        openBackupRow(app)
        return app
    }

    @MainActor
    private func openBackupRow(_ app: XCUIApplication) {
        app.swipeUp()
        BackupSetupUITests.element("privacy-row-secure-backups", in: app).tap()
    }

    @MainActor
    private func setup(_ app: XCUIApplication, paid: Bool = true) {
        let next = app.buttons["backup-setup-continue"]
        XCTAssertTrue(next.waitForExistence(timeout: UIWait.standard))
        next.tap()
        let paidCard = BackupSetupUITests.element("backup-setup-tier-paid", in: app)
        let freeCard = BackupSetupUITests.element("backup-setup-tier-free", in: app)
        if paid {
            paidCard.tap()
        }
        XCTAssertEqual(paidCard.isSelected, paid)
        XCTAssertEqual(freeCard.isSelected, !paid)
        // TierCards' minimum content height (44) plus its two 14-point padding edges.
        XCTAssertGreaterThanOrEqual(paidCard.frame.height, 72)
        XCTAssertGreaterThanOrEqual(freeCard.frame.height, 72)
        let password = BackupSetupUITests.element("backup-setup-password-manager", in: app)
        let printButton = BackupSetupUITests.element("backup-setup-print", in: app)
        XCTAssertGreaterThanOrEqual(password.frame.height, 48)
        XCTAssertGreaterThanOrEqual(printButton.frame.height, 48)
        let acknowledge = BackupSetupUITests.element("backup-setup-acknowledge", in: app)
        acknowledge.tap()
        XCTAssertTrue(BackupSetupUITests.wait(acknowledge, "value == 'Checked'"))
        let turnOn = BackupSetupUITests.element("backup-setup-turn-on", in: app)
        XCTAssertGreaterThanOrEqual(turnOn.frame.height, 52)
        turnOn.tap()
        for (index, value) in ["aaas", "2diq", "depb", "kjth"].enumerated() {
            let field = app.textFields["backup-setup-confirm-field-\(index)"]
            XCTAssertTrue(field.waitForExistence(timeout: UIWait.standard))
            field.tap()
            field.typeText(value + "\n")
        }
        BackupSetupUITests.element("backup-setup-confirm", in: app).tap()
        XCTAssertTrue(app.buttons["backup-now"].waitForExistence(timeout: UIWait.standard))
        XCTAssertEqual(app.staticTexts["backup-last-success"].label, "Never")
    }

    @MainActor
    private func expectCounts(_ counts: String, in app: XCUIApplication) {
        let probe = app.staticTexts["ui-test-paid-media-put-count"]
        XCTAssertTrue(BackupSetupUITests.wait(probe, "label == '\(counts)' AND value == 'idle'"))
    }

    @MainActor
    func testRelaunchSkipsCompletedMedia() {
        let app = open(mode: "ready")
        setup(app)
        XCTAssertEqual(app.staticTexts["backup-setup-active-tier"].label, "Current tier: All media")
        BackupSetupUITests.element("backup-now", in: app).tap()
        expectCounts("2:1", in: app)
        XCTAssertTrue(BackupSetupUITests.wait(app.staticTexts["backup-last-success"], "label != 'Never'"))
        BackupSetupUITests.element("backup-now", in: app).tap()
        expectCounts("2:2", in: app)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "paid-backup-complete"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        app.terminate()
        MsgrLaunch.relaunch(app)
        XCTAssertTrue(app.staticTexts["title-chats"].waitForExistence(timeout: UIWait.standard))
        app.tabBars.buttons["tab-settings"].tap()
        app.buttons["settings-row-privacy"].tap()
        XCTAssertTrue(app.staticTexts["title-privacy"].waitForExistence(timeout: UIWait.standard))
        openBackupRow(app)
        XCTAssertTrue(app.buttons["backup-now"].waitForExistence(timeout: UIWait.standard))
        expectCounts("2:2", in: app)
        XCTAssertEqual(app.staticTexts["backup-setup-active-tier"].label, "Current tier: All media")
        BackupSetupUITests.element("backup-now", in: app).tap()
        expectCounts("2:3", in: app)
        XCTAssertEqual(app.staticTexts["backup-media-progress"].label, "Media saved: 2 of 2")
        XCTAssertFalse(app.staticTexts["backup-now-failure"].exists)
    }

    @MainActor
    func testPartialFailureKeepsLastBackupAndRetriesOnlyMissingMedia() {
        let app = open(mode: "partial")
        setup(app)
        BackupSetupUITests.element("backup-now", in: app).tap()
        XCTAssertTrue(app.staticTexts["backup-now-failure"].waitForExistence(timeout: UIWait.standard))
        expectCounts("2:0", in: app)
        XCTAssertEqual(app.staticTexts["backup-last-success"].label, "Never")
        XCTAssertEqual(app.staticTexts["backup-media-progress"].label, "Media saved: 1 of 2")
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "paid-backup-partial-failure"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        BackupSetupUITests.element("backup-now", in: app).tap()
        expectCounts("3:1", in: app)
        XCTAssertEqual(app.staticTexts["backup-media-progress"].label, "Media saved: 2 of 2")
        XCTAssertFalse(app.staticTexts["backup-now-failure"].exists)
    }

    @MainActor
    func testProviderDenialPreservesConfirmedFreeTierAndShowsFailure() {
        let app = open(mode: "deny")
        setup(app, paid: false)
        BackupSetupUITests.element("backup-setup-tier-paid", in: app).tap()
        BackupSetupUITests.element("backup-setup-apply-tier", in: app).tap()
        XCTAssertTrue(app.staticTexts["backup-setup-failure"].waitForExistence(timeout: UIWait.standard))
        XCTAssertEqual(app.staticTexts["backup-setup-active-tier"].label, "Current tier: Free")
        XCTAssertTrue(BackupSetupUITests.element("backup-setup-tier-free", in: app).isSelected)
        XCTAssertFalse(BackupSetupUITests.element("backup-setup-tier-paid", in: app).isSelected)
        XCTAssertEqual(app.staticTexts["backup-last-success"].label, "Never")
        expectCounts("0:0", in: app)
    }
}
