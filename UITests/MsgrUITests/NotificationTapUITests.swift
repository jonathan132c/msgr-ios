import XCTest

/// MSGR-4.21-IOS AC3: a tap on a notification the Notification Service Extension rewrote opens that message's
/// conversation — from a cold launch and from a suspended app, and only after Unlock while the app lock is on. Driven
/// through the DEBUG-only seeded launch (`-msgr-ui-test-keychain registered`, `-msgr-ui-test-chats conversation`) and
/// `-msgr-ui-test-notification-tap cold|resume` (`UITestNotificationTap`), which hands the app delegate's own system
/// entry point (MSGR-4.25-IOS) a response carrying the extension's rewritten metadata (the local message id only). The
/// simulator receives no APNs push; a real SpringBoard banner tap is NotificationTapBannerUITests. The physical-device
/// run is docs/manual-tests.md's MSGR-4.21-IOS section.
final class NotificationTapUITests: XCTestCase {
    private static let target = "Tapped notification target"

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testATapThatLaunchesTheAppOpensThatConversation() {
        let app = Self.launch(moment: "cold")

        Self.assertOpenedTheTappedConversation(app)
    }

    @MainActor
    func testATapThatLaunchesALockedAppOpensThatConversationOnlyAfterUnlock() {
        let app = Self.launch(moment: "cold", appLock: "locked")
        let unlock = app.buttons["app-lock-unlock"]
        XCTAssertTrue(unlock.waitForExistence(timeout: 10), "the lock screen never appeared")
        XCTAssertFalse(Self.element("conversation-title", in: app).exists, "the conversation opened behind the lock")

        unlock.tap()

        Self.assertOpenedTheTappedConversation(app)
    }

    @MainActor
    func testATapOnASuspendedAppOpensThatConversation() {
        let app = Self.launch(moment: "resume")
        XCTAssertTrue(app.staticTexts["title-chats"].waitForExistence(timeout: 10), "Chats never appeared")

        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10), "the app never went to the background")
        app.activate()

        Self.assertOpenedTheTappedConversation(app)
    }

    @MainActor
    func testATapOnASuspendedLockedAppOpensThatConversationOnlyAfterUnlock() {
        let app = Self.launch(moment: "resume", appLock: "relock")
        let unlock = app.buttons["app-lock-unlock"]
        XCTAssertTrue(unlock.waitForExistence(timeout: 10), "the lock screen never appeared")
        unlock.tap()
        XCTAssertTrue(app.staticTexts["title-chats"].waitForExistence(timeout: 10), "Unlock did not reveal the chats")

        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10), "the app never went to the background")
        app.activate()

        XCTAssertTrue(unlock.waitForExistence(timeout: 10), "the return did not lock the app")
        XCTAssertFalse(Self.element("conversation-title", in: app).exists, "the conversation opened behind the lock")
        unlock.tap()
        Self.assertOpenedTheTappedConversation(app)
    }

    // MARK: - Helpers

    @MainActor
    private static func launch(moment: String, appLock: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += [
            "-msgr-ui-test-keychain", "registered",
            "-msgr-ui-test-chats", "conversation",
            "-msgr-ui-test-notification-tap", moment,
        ]
        if let appLock {
            app.launchArguments += ["-msgr-ui-test-app-lock", appLock]
        }
        app.launch()
        return app
    }

    /// The conversation screen is up on Mara's chat and shows the message the notification named.
    @MainActor
    private static func assertOpenedTheTappedConversation(
        _ app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let title = element("conversation-title", in: app)
        XCTAssertTrue(
            title.waitForExistence(timeout: 15), "the tap did not open a conversation", file: file, line: line
        )
        XCTAssertEqual(title.label, "Mara Okafor", file: file, line: line)
        let message = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", target)).firstMatch
        XCTAssertTrue(
            message.waitForExistence(timeout: UIWait.standard),
            "the opened conversation does not show the tapped message", file: file, line: line
        )
    }

    @MainActor
    private static func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }
}
