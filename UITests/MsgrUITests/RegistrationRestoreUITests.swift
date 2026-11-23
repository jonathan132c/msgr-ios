import XCTest

/// MSGR-9.6-IOS AC4: the registration Restore from backup step over a DEBUG-only launch
/// (`-msgr-ui-test-keychain empty -msgr-ui-test-backups restore-success|restore-wrong-key`) whose scripted service
/// never reaches a server: `restore-success` accepts only the contract's vector key, `restore-wrong-key` refuses every
/// key as the archive's first chunk would. A wrong key shows exactly "That key doesn't open a backup" and keeps the
/// step up; the vector key, typed group by group in capitals, restores and offers Continue. Every control is at least
/// 44 pt.
final class RegistrationRestoreUITests: XCTestCase {
    /// The contract vector key (bytes 0x00…0x27), as the user reads it off the saved key, in capitals.
    private static let groups = "AAAS EA2E AWDA QCAJ BIFS 2DIQ B6IB CESV CSKT NF22 DEPB YHA7 D2RU AIJC ENUC KJTH"
        .split(separator: " ").map(String.init)

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    private func launch(_ mode: String) -> XCUIApplication {
        MsgrLaunch.app(arguments: ["-msgr-ui-test-keychain", "empty", "-msgr-ui-test-backups", mode])
    }

    @MainActor
    private func enterKey(_ app: XCUIApplication) {
        let offer = app.buttons["registration-restore-offer"]
        XCTAssertTrue(offer.waitForExistence(timeout: UIWait.standard), "the restore step never appeared")
        XCTAssertGreaterThanOrEqual(offer.frame.height, 44)
        XCTAssertGreaterThanOrEqual(app.buttons["registration-restore-skip"].frame.height, 44)
        offer.tap()
        for (index, group) in Self.groups.enumerated() {
            let field = app.textFields["registration-restore-group-\(index)"]
            XCTAssertTrue(field.waitForExistence(timeout: UIWait.standard), "group \(index) is missing")
            XCTAssertGreaterThanOrEqual(field.frame.height, 44)
            field.tap()
            field.typeText(group)
        }
    }

    @MainActor
    func testAWrongKeySaysThatKeyDoesNotOpenABackup() {
        let app = launch("restore-wrong-key")
        enterKey(app)
        let restore = app.buttons["registration-restore-submit"]
        XCTAssertTrue(restore.isEnabled, "a complete key must enable Restore")
        restore.tap()
        let failure = app.staticTexts["registration-restore-failure"]
        XCTAssertTrue(failure.waitForExistence(timeout: UIWait.standard), "no failure shown")
        XCTAssertEqual(failure.label, "That key doesn't open a backup")
        XCTAssertTrue(app.buttons["registration-restore-submit"].exists, "a wrong key must keep the step up")
    }

    @MainActor
    func testTheRightKeyRestoresAndOffersContinue() {
        let app = launch("restore-success")
        enterKey(app)
        app.buttons["registration-restore-submit"].tap()
        let done = app.buttons["registration-restore-continue"]
        XCTAssertTrue(done.waitForExistence(timeout: UIWait.standard), "the restore never finished")
        XCTAssertGreaterThanOrEqual(done.frame.height, 44)
        XCTAssertEqual(app.staticTexts["registration-restore-title"].label, "Your chats are back")
        XCTAssertFalse(app.staticTexts["registration-restore-failure"].exists)
    }
}
