import XCTest

/// MSGR-9.7-IOS: Turn off on the configured Secure backups screen and the Privacy row's last-backup time, over
/// DEBUG-only seeded launches (`-msgr-ui-test-backups off-success|off-fail|info-on`) whose scripted lifecycle and
/// backup info (`PrivacySettingsFixture.BackupLifecycle` / `.BackupInfo`) never reach a server. Launch, wait and
/// lookup helpers are `BackupSetupUITests'`.
final class BackupOffUITests: XCTestCase, PressTraceReading {
    override func setUp() {
        continueAfterFailure = false
    }

    /// AC4: the confirmation names the consequence; confirmed, the screen says the stored copy was deleted and the
    /// Privacy row reads Off.
    @MainActor
    func testConfirmedTurnOffDeletesTheStoredCopyAndPrivacyReadsOff() throws {
        let app = Self.openConfigured(mode: "off-success", tracePress: true)
        let button = BackupSetupUITests.element("backup-turn-off", in: app)
        XCTAssertGreaterThanOrEqual(button.frame.height, 44)
        button.tap()
        let alert = app.alerts["Turn off backups?"]
        XCTAssertTrue(alert.waitForExistence(timeout: UIWait.standard), "no confirmation")
        XCTAssertTrue(alert.staticTexts["Turn off backups?"].exists)
        XCTAssertTrue(
            alert.staticTexts[
                "Turning backups off deletes the stored copy. It can't be recovered, and this phone stops backing up."
            ].exists,
            "the confirmation does not name the consequence"
        )
        let delete = alert.buttons["Turn off and delete"].firstMatch
        let target = delete.frame
        delete.press(forDuration: 0.8)
        let done = app.staticTexts["backup-turned-off"]
        XCTAssertTrue(done.waitForExistence(timeout: UIWait.standard), "Turn off never finished")
        XCTAssertEqual(done.label, "Backups are off. The stored copy was deleted.")
        try assertHeldPaint("msgr-alert-backup-delete", matches: target, in: app)
        app.buttons["backup-setup-back"].tap()
        XCTAssertTrue(BackupSetupUITests.wait(
            BackupSetupUITests.element("privacy-row-secure-backups", in: app),
            "value == 'Off'"
        ))
    }

    /// AC4: Cancel deletes nothing and the configured screen stays.
    @MainActor
    func testCancelKeepsBackupsOn() throws {
        let app = Self.openConfigured(mode: "off-success", tracePress: true)
        BackupSetupUITests.element("backup-turn-off", in: app).tap()
        let alert = app.alerts["Turn off backups?"]
        XCTAssertTrue(alert.waitForExistence(timeout: UIWait.standard))
        let cancel = alert.buttons["Cancel"].firstMatch
        let delete = alert.buttons["Turn off and delete"].firstMatch
        let cancelFrame = cancel.frame
        let deleteFrame = delete.frame
        XCTAssertFalse(cancelFrame.intersects(deleteFrame.insetBy(dx: 1, dy: 1)))
        let outside = app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: app.frame.midX, dy: alert.frame.minY - 12))
        outside.tap()
        XCTAssertFalse(alert.waitForNonExistence(timeout: 1), "an outside tap dismissed the backup confirmation")
        XCTAssertEqual(cancel.frame, cancelFrame)
        XCTAssertEqual(delete.frame, deleteFrame)
        cancel.press(forDuration: 0.8)
        XCTAssertTrue(alert.waitForNonExistence(timeout: UIWait.standard))
        XCTAssertTrue(app.buttons["backup-turn-off"].waitForExistence(timeout: UIWait.standard))
        XCTAssertFalse(app.staticTexts["backup-turned-off"].exists)
        try assertHeldPaint("msgr-alert-backup-cancel", matches: cancelFrame, in: app)
    }

    /// AC4: a failed deletion is reported and nothing claims the stored backup was deleted.
    @MainActor
    func testAFailedDeletionIsReportedWithoutClaimingTheBackupWasDeleted() {
        let app = Self.openConfigured(mode: "off-fail")
        BackupSetupUITests.element("backup-turn-off", in: app).tap()
        let alert = app.alerts["Turn off backups?"]
        XCTAssertTrue(alert.waitForExistence(timeout: UIWait.standard))
        alert.buttons["Turn off and delete"].firstMatch.tap()
        let failure = app.staticTexts["backup-turn-off-failure"]
        XCTAssertTrue(failure.waitForExistence(timeout: UIWait.standard), "no failure shown")
        XCTAssertEqual(
            failure.label,
            "Couldn't delete your stored backup, so backups are still on. Check your connection and try again."
        )
        XCTAssertFalse(app.staticTexts["backup-turned-off"].exists)
        XCTAssertTrue(app.buttons["backup-turn-off"].exists, "Turn off must stay available to retry")
    }

    /// AC3: GET /backups/info's verified time fills the Privacy row as On · last backup <relative>.
    @MainActor
    func testPrivacyShowsTheLastVerifiedBackup() {
        let app = BackupSetupUITests.openPrivacy(extraArguments: ["-msgr-ui-test-backups", "info-on"])
        app.swipeUp()
        XCTAssertTrue(BackupSetupUITests.wait(
            BackupSetupUITests.element("privacy-row-secure-backups", in: app),
            "value == 'On · last backup 2 hours ago'"
        ), "the row did not show the verified last backup")
    }

    /// Opens the configured Secure backups screen of a `-msgr-ui-test-backups <mode>` launch.
    @MainActor
    private static func openConfigured(mode: String, tracePress: Bool = false) -> XCUIApplication {
        let app = BackupSetupUITests.openPrivacy(extraArguments: ["-msgr-ui-test-backups", mode]
            + (tracePress ? ["-msgr-ui-test-press-probe"] : []))
        let row = BackupSetupUITests.element("privacy-row-secure-backups", in: app)
        // Secure backups is Privacy's last row: scroll to the end so the tap is not taken by the home indicator.
        app.swipeUp()
        row.tap()
        XCTAssertTrue(
            app.buttons["backup-turn-off"].waitForExistence(timeout: UIWait.standard),
            "Turn off never appeared"
        )
        return app
    }

    @MainActor
    private func assertHeldPaint(_ identifier: String, matches target: CGRect, in app: XCUIApplication) throws {
        let trace = try waitForRelease(identifier, in: app)
        let held = try XCTUnwrap(trace.last { $0.paint.pressed && $0.paint.isExpanded && $0.paint.opacity == 1 })
        XCTAssertEqual(held.paint.nominal.width, target.width, accuracy: 1)
        XCTAssertEqual(held.paint.nominal.height, target.height, accuracy: 1)
    }
}
