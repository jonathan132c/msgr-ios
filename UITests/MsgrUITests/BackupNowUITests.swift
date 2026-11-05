import XCTest

/// MSGR-9.4-IOS: Back up now on the configured Secure backups screen of a DEBUG-only seeded launch
/// (`-msgr-ui-test-backups backup-now-success|backup-now-fail|backup-now-paid`): a configured backup last uploaded
/// 15 Jan 2026, 12:00 UTC, over scripted runs (`PrivacySettingsFixture.BackupRuns`) that never reach a server.
/// Launch, wait and lookup helpers are `BackupSetupUITests`'.
final class BackupNowUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    /// AC3: a successful Back up now updates the Last backup row to the recorded time and Privacy reads On; the button
    /// is the 44 pt-or-taller primary control.
    @MainActor
    func testBackUpNowSuccessRecordsTheNewLastBackupTime() {
        let app = Self.openConfigured(mode: "backup-now-success")
        let last = app.staticTexts["backup-last-success"]
        XCTAssertEqual(last.label, "15 Jan 2026, 12:00")
        let button = BackupSetupUITests.element("backup-now", in: app)
        XCTAssertGreaterThanOrEqual(button.frame.height, 44)
        button.tap()
        XCTAssertTrue(
            BackupSetupUITests.wait(last, "label == '15 Jan 2026, 13:00'"),
            "Last backup did not move to the new time"
        )
        XCTAssertFalse(app.staticTexts["backup-now-failure"].exists)
        app.buttons["backup-setup-done"].tap()
        XCTAssertTrue(
            app.staticTexts["title-privacy"].waitForExistence(timeout: UIWait.standard),
            "Done did not return to Privacy"
        )
        XCTAssertTrue(BackupSetupUITests.wait(
            BackupSetupUITests.element("privacy-row-secure-backups", in: app),
            "value == 'On'"
        ))
    }

    /// AC3: a failed upload shows its error and the Last backup row reads exactly what it read before.
    @MainActor
    func testBackUpNowFailureShowsTheErrorAndKeepsLastBackup() {
        let app = Self.openConfigured(mode: "backup-now-fail")
        let last = app.staticTexts["backup-last-success"]
        let before = last.label
        BackupSetupUITests.element("backup-now", in: app).tap()
        let failure = app.staticTexts["backup-now-failure"]
        XCTAssertTrue(failure.waitForExistence(timeout: UIWait.standard), "no error shown")
        XCTAssertEqual(failure.label, "Backup failed. Check your connection and try again.")
        XCTAssertEqual(last.label, before, "a failed upload changed Last backup")
    }

    /// AC5: with the paid tier selected but not active, Back up now says so and records nothing.
    @MainActor
    func testBackUpNowWithAnInactivePaidTierSaysSoAndRecordsNothing() {
        let app = Self.openConfigured(mode: "backup-now-paid")
        let last = app.staticTexts["backup-last-success"]
        let before = last.label
        BackupSetupUITests.element("backup-now", in: app).tap()
        let failure = app.staticTexts["backup-now-failure"]
        XCTAssertTrue(failure.waitForExistence(timeout: UIWait.standard), "no paid-tier message shown")
        XCTAssertEqual(
            failure.label,
            "The paid tier isn't active yet, so nothing was backed up. Free backups were not used instead."
        )
        XCTAssertEqual(last.label, before)
    }

    /// Opens the configured Secure backups screen of a `-msgr-ui-test-backups <mode>` launch and waits for the
    /// recorded last backup to load.
    @MainActor
    private static func openConfigured(mode: String) -> XCUIApplication {
        let app = BackupSetupUITests.openPrivacy(extraArguments: ["-msgr-ui-test-backups", mode])
        let row = BackupSetupUITests.element("privacy-row-secure-backups", in: app)
        // Secure backups is Privacy's last row: scroll to the end so the tap is not taken by the home indicator.
        app.swipeUp()
        row.tap()
        XCTAssertTrue(
            app.buttons["backup-now"].waitForExistence(timeout: UIWait.standard),
            "Back up now never appeared"
        )
        XCTAssertTrue(
            BackupSetupUITests.wait(app.staticTexts["backup-last-success"], "label == '15 Jan 2026, 12:00'"),
            "the recorded last backup never loaded"
        )
        return app
    }
}
