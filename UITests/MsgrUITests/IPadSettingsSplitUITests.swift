import XCTest

/// MSGR-32.7-IOS AC1, the iPad UI pass (`make uitest-ipad`): at regular width Settings is the artboard's full-window
/// two columns (design/msgr/iPadSettings.dc.html) — the 380 pt list of eleven rows beside the detail, which shows
/// Privacy first — and selecting Notifications swaps ONLY the detail. "< Chats" returns to the three-column shell.
///
/// On an iPhone destination (the focused iPhone pass may select it) the shell is compact by design, so the suite skips
/// there rather than asserting a layout the device never shows: a Skipped run is NOT a pass, so the proof is the iPad
/// run's result. The device check lives only in this test target: app code decides by the size class alone.
final class IPadSettingsSplitUITests: XCTestCase {
    /// The list rows in the artboard's top-to-bottom order (`settings-split-row-<id>`).
    private static let rows = [
        "profile", "account", "linked-devices", "appearance", "chats", "stories", "notifications", "privacy",
        "data-and-storage", "secure-backups", "help",
    ]

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testSettingsShowsTheListBesidePrivacyAndSelectingNotificationsSwapsOnlyTheDetail() throws {
        let app = try Self.settingsApp()
        let list = element(in: app, "settings-split-list")
        let detail = element(in: app, "settings-split-detail")
        XCTAssertTrue(list.waitForExistence(timeout: UIWait.standard), "the Settings list never appeared")
        XCTAssertTrue(detail.waitForExistence(timeout: UIWait.standard), "the Settings detail never appeared")

        // The list: the title and the eleven rows in artboard order, each at least 44 pt tall.
        XCTAssertEqual(app.staticTexts["title-settings"].label, "Settings")
        let rows = Self.rows.map { element(in: app, "settings-split-row-\($0)") }
        for (row, name) in zip(rows, Self.rows) {
            XCTAssertTrue(row.waitForExistence(timeout: UIWait.standard), "the list has no \(name) row")
            XCTAssertGreaterThanOrEqual(row.frame.height, 44, "\(name) row is under the 44 pt target")
        }
        XCTAssertEqual(rows.map(\.frame.minY), rows.map(\.frame.minY).sorted(), "the rows are out of design order")

        // Measured layout: a 380 pt list with the detail beside it, no sidebar.
        XCTAssertEqual(list.frame.width, 380, accuracy: 0.5, "the list is not 380 pt wide")
        XCTAssertGreaterThanOrEqual(detail.frame.minX, list.frame.maxX - 0.5, "the detail is not beside the list")
        XCTAssertLessThan(detail.frame.minY, list.frame.maxY, "the detail is not level with the list")
        XCTAssertLessThan(list.frame.minY, detail.frame.maxY, "the list is not level with the detail")
        XCTAssertFalse(element(in: app, "sidebar").exists, "the artboard has no sidebar on Settings")

        // Privacy is the default detail, drawn right of the list, and its row is the selected one.
        let privacyTitle = element(in: app, "title-privacy")
        let readReceipts = element(in: app, "privacy-row-read-receipts")
        XCTAssertTrue(privacyTitle.waitForExistence(timeout: UIWait.standard), "Privacy is not the default detail")
        XCTAssertTrue(readReceipts.waitForExistence(timeout: UIWait.standard), "Privacy shows no Read receipts row")
        XCTAssertGreaterThan(privacyTitle.frame.minX, list.frame.maxX)
        XCTAssertGreaterThan(readReceipts.frame.minX, list.frame.maxX)
        XCTAssertTrue(element(in: app, "settings-split-row-privacy").isSelected)

        // Selecting Notifications swaps the detail and nothing else.
        let listFrame = list.frame
        let detailFrame = detail.frame
        let labels = rows.map(\.label)
        element(in: app, "settings-split-row-notifications").tap()
        let notificationsTitle = element(in: app, "title-notifications")
        XCTAssertTrue(
            notificationsTitle.waitForExistence(timeout: UIWait.standard), "Notifications did not replace the detail"
        )
        wait(until: "Privacy leaves the detail", privacyTitle, matches: "exists == false")
        XCTAssertGreaterThan(notificationsTitle.frame.minX, list.frame.maxX)
        XCTAssertEqual(list.frame.width, listFrame.width, accuracy: 0.5)
        XCTAssertEqual(list.frame.minX, listFrame.minX, accuracy: 0.5)
        XCTAssertEqual(detail.frame.minX, detailFrame.minX, accuracy: 0.5)
        XCTAssertEqual(detail.frame.width, detailFrame.width, accuracy: 0.5)
        XCTAssertEqual(rows.map(\.label), labels, "selecting a page changed the list")
        XCTAssertEqual(app.staticTexts["title-settings"].label, "Settings")
        XCTAssertTrue(element(in: app, "settings-split-row-notifications").isSelected)
        XCTAssertFalse(element(in: app, "settings-split-row-privacy").isSelected)
    }

    @MainActor
    func testBackToChatsLeavesSettingsForTheThreeColumnShell() throws {
        let app = try Self.settingsApp()
        let back = element(in: app, "settings-split-back")
        XCTAssertTrue(back.waitForExistence(timeout: UIWait.standard), "the Settings list has no back link")
        XCTAssertEqual(back.label, "Chats")
        XCTAssertGreaterThanOrEqual(back.frame.height, 44)
        back.tap()
        XCTAssertTrue(app.staticTexts["title-chats"].waitForExistence(timeout: UIWait.standard))
        XCTAssertTrue(element(in: app, "sidebar-chats").waitForExistence(timeout: UIWait.standard))
        XCTAssertFalse(element(in: app, "settings-split-list").exists)
    }

    /// MSGR-32.15-IOS: a LINKED iPad (`registered-linked`: device 4, the fixture's "iPad") leaves account-level
    /// controls to the phone: no registration lock row, Secure backups shows the phone's status read-only with no
    /// setup action, and Linked devices shows this iPad's own status with no Link new device button.
    @MainActor
    func testLinkedIPadSettingsHidePhoneOnlyControls() throws {
        let app = try Self.settingsApp(keychain: "registered-linked")
        XCTAssertTrue(
            element(in: app, "privacy-row-read-receipts").waitForExistence(timeout: UIWait.standard),
            "Privacy shows no Read receipts row"
        )
        XCTAssertFalse(
            element(in: app, "privacy-row-registration-lock").exists, "a linked iPad shows the registration lock"
        )

        element(in: app, "settings-split-row-secure-backups").tap()
        let status = element(in: app, "linked-backup-status")
        XCTAssertTrue(status.waitForExistence(timeout: UIWait.standard), "Secure backups shows no read-only status")
        XCTAssertEqual(element(in: app, "linked-backup-status-value").label, "Managed on your phone")
        XCTAssertFalse(element(in: app, "backup-setup-title").exists, "recovery-key setup opened on a linked iPad")
        XCTAssertFalse(element(in: app, "backup-setup-copy").exists, "a recovery key is offered on a linked iPad")

        element(in: app, "settings-split-row-linked-devices").tap()
        XCTAssertTrue(
            element(in: app, "linked-devices-this-device").waitForExistence(timeout: UIWait.standard),
            "Linked devices shows no own status"
        )
        XCTAssertFalse(element(in: app, "linked-devices-link").exists, "a linked iPad offers Link new device")
        XCTAssertFalse(element(in: app, "linked-devices-list").exists, "a linked iPad lists the phone's devices")
    }

    /// The signed-in launch on an iPad destination (skipped before launching anywhere else), on the Settings split.
    @MainActor
    private static func settingsApp(keychain: String = "registered") throws -> XCUIApplication {
        try XCTSkipUnless(
            UIDevice.current.userInterfaceIdiom == .pad,
            "the regular Settings split is asserted on the iPad pass only"
        )
        let app = MsgrLaunch.app(arguments: ["-msgr-ui-test-keychain", keychain])
        let settings = app.descendants(matching: .any).matching(identifier: "sidebar-settings").firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: UIWait.standard), "the sidebar never appeared")
        settings.tap()
        return app
    }

    @MainActor
    private func element(in app: XCUIApplication, _ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    @MainActor
    private func wait(until description: String, _ element: XCUIElement, matches format: String) {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: format), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: UIWait.standard), .completed, description)
    }
}
