import XCTest

/// MSGR-4.25-IOS: a tap on a REAL system banner, on SpringBoard, with the app in the background — the path that aborted
/// the app on every tap (UIKit's completion of the delegate callback ran off the main thread). The DEBUG-only
/// `-msgr-ui-test-notification-banner message|local|inbox` launch (`UITestNotificationBanner`) asks for the real
/// notification permission (accepted here on SpringBoard) and, once the app is backgrounded, posts a notification: the
/// extension-rewritten content naming a stored message, the app's own `LocalMessageNotifier` banner naming it, or the
/// relay's generic alert with no id.
/// Each test asserts the app is still running in the foreground AND which screen it shows, separately. The device run
/// on both phones is docs/manual-tests.md's MSGR-4.25-IOS section.
final class NotificationTapBannerUITests: XCTestCase {
    private static let target = "Tapped notification target"

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testTappingAMessageBannerOpensThatConversationWithoutCrashing() {
        let app = Self.launch(kind: "message")
        XCTAssertTrue(app.staticTexts["title-chats"].waitForExistence(timeout: UIWait.standard), "Chats never appeared")

        Self.tapBanner(in: app)

        Self.assertOpenedTheTappedConversation(app)
    }

    /// The app's OWN banner (the production `LocalMessageNotifier.content`, as a background socket or silent-wake
    /// delivery posts it), tapped on SpringBoard with the app in the background.
    @MainActor
    func testTappingTheAppsOwnBannerOpensThatConversationWithoutCrashing() {
        let app = Self.launch(kind: "local")
        XCTAssertTrue(app.staticTexts["title-chats"].waitForExistence(timeout: UIWait.standard), "Chats never appeared")

        Self.tapBanner(in: app)

        Self.assertOpenedTheTappedConversation(app)
    }

    @MainActor
    func testTappingTheGenericAlertOpensChatsWithoutCrashing() {
        let app = Self.launch(kind: "inbox")
        XCTAssertTrue(app.staticTexts["title-chats"].waitForExistence(timeout: UIWait.standard), "Chats never appeared")
        // Leave Chats first, so only the tap can bring it back.
        app.tabBars.buttons["tab-settings"].tap()
        XCTAssertTrue(
            app.staticTexts["title-chats"].waitForNonExistence(timeout: UIWait.standard),
            "Settings did not replace Chats"
        )

        Self.tapBanner(in: app)

        XCTAssertTrue(
            app.staticTexts["title-chats"].waitForExistence(timeout: UIWait.standard),
            "the tap did not show Chats"
        )
        XCTAssertFalse(Self.element("conversation-title", in: app).exists, "a generic alert opened a conversation")
        XCTAssertEqual(app.state, .runningForeground, "the app did not survive the tap")
    }

    @MainActor
    func testTappingAMessageBannerWhileLockedShowsTheLockThenTheConversation() {
        let app = Self.launch(kind: "message", appLock: "locked")
        let unlock = app.buttons["app-lock-unlock"]
        XCTAssertTrue(unlock.waitForExistence(timeout: UIWait.standard), "the lock screen never appeared")

        Self.tapBanner(in: app)

        XCTAssertTrue(unlock.waitForExistence(timeout: UIWait.standard), "the tap did not show the lock screen")
        XCTAssertFalse(Self.element("conversation-title", in: app).exists, "the conversation opened behind the lock")
        XCTAssertEqual(app.state, .runningForeground, "the app did not survive the tap")
        unlock.tap()
        Self.assertOpenedTheTappedConversation(app)
    }

    // MARK: - Helpers

    @MainActor
    private static func launch(kind: String, appLock: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += [
            "-msgr-ui-test-keychain", "registered",
            "-msgr-ui-test-chats", "conversation",
            "-msgr-ui-test-notification-banner", kind,
        ]
        if let appLock {
            app.launchArguments += ["-msgr-ui-test-app-lock", appLock]
        }
        app.launch()
        acceptPermission(in: app)
        return app
    }

    /// Waits for the seam to report it is armed, accepting the system permission prompt when it is up (a simulator
    /// that was asked before shows none).
    @MainActor
    private static func acceptPermission(
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let probe = element("ui-test-notification-banner", in: app)
        XCTAssertTrue(
            probe.waitForExistence(timeout: UIWait.standard),
            "the banner seam never appeared", file: file, line: line
        )
        let allow = springboard.alerts.buttons["Allow"]
        for _ in 0 ..< 6 where probe.label == "waiting" {
            if allow.waitForExistence(timeout: UIWait.probe) {
                allow.tap()
            }
        }
        let settled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label != %@", "waiting"), object: probe)
        _ = XCTWaiter().wait(for: [settled], timeout: UIWait.standard)
        XCTAssertEqual(probe.label, "armed", "notification permission was not granted", file: file, line: line)
    }

    /// Backgrounds the app, waits for the scheduled banner on SpringBoard, taps it and waits for the foreground.
    @MainActor
    private static func tapBanner(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        XCUIDevice.shared.press(.home)
        let banner = springboard.descendants(matching: .any).matching(
            NSPredicate(format: "identifier == %@ OR label CONTAINS %@", "NotificationShortLookView", "New message")
        ).firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: UIWait.standard), "no banner appeared", file: file, line: line)
        banner.tap()
        XCTAssertTrue(
            app.wait(for: .runningForeground, timeout: UIWait.standard),
            "the tap did not bring the app to the foreground", file: file, line: line
        )
    }

    /// The conversation screen is up on Mara's chat, shows the message the notification named, and the app is alive.
    @MainActor
    private static func assertOpenedTheTappedConversation(
        _ app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let title = element("conversation-title", in: app)
        XCTAssertTrue(
            title.waitForExistence(timeout: UIWait.standard),
            "the tap did not open a conversation", file: file, line: line
        )
        XCTAssertEqual(title.label, "Mara Okafor", file: file, line: line)
        let message = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", target)).firstMatch
        XCTAssertTrue(
            message.waitForExistence(timeout: UIWait.standard),
            "the opened conversation does not show the tapped message", file: file, line: line
        )
        XCTAssertEqual(app.state, .runningForeground, "the app did not survive the tap", file: file, line: line)
    }

    @MainActor
    private static var springboard: XCUIApplication {
        XCUIApplication(bundleIdentifier: "com.apple.springboard")
    }

    @MainActor
    private static func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }
}
