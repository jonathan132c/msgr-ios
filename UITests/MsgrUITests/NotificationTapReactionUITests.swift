import XCTest

/// MSGR-19.5-IOS AC1 / AC2, driven on SpringBoard: with the app in the background, Mara's reaction to this account's
/// text / photo / file (stored through the production `MessageStore.apply`, read back through the reaction read model)
/// is posted as the production `LocalMessageNotifier` banner (`-msgr-ui-test-notification-banner reaction-*`,
/// DEBUG-only `UITestNotificationBanner`). The test observes the DELIVERED system notification — its title is the
/// reactor's name, its body "Mara Okafor loves your message" (MSGR-5.26-IOS: the fixture reacts ❤️; the copy follows
/// the emoji, never the target) — then taps it and lands in her chat. A simulator receives no
/// APNs push; the decrypt-then-compose path behind the push is pinned by ExtensionReactionNotificationTests, and the
/// on-device two-account run is docs/manual-tests.md's MSGR-19.5-IOS section.
final class NotificationTapReactionUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testABackgroundedReactionToMyTextShowsLovesYourMessageAndOpensHerChat() {
        let app = Self.launch(kind: "reaction-comment")

        let banner = Self.deliveredBanner(containing: "Mara Okafor loves your message", in: app)

        XCTAssertTrue(banner.label.contains("Mara Okafor"), "the title is not the reactor's name: \(banner.label)")
        banner.tap()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: UIWait.standard), "the tap did not open the app")
        let title = Self.element("conversation-title", in: app)
        XCTAssertTrue(title.waitForExistence(timeout: UIWait.standard), "the tap opened no conversation")
        XCTAssertEqual(title.label, "Mara Okafor")
    }

    @MainActor
    func testABackgroundedReactionToMyPhotoShowsLovesYourMessage() {
        let app = Self.launch(kind: "reaction-photo")
        _ = Self.deliveredBanner(containing: "Mara Okafor loves your message", in: app)
    }

    @MainActor
    func testABackgroundedReactionToMyFileShowsLovesYourMessage() {
        let app = Self.launch(kind: "reaction-file")
        _ = Self.deliveredBanner(containing: "Mara Okafor loves your message", in: app)
    }

    // MARK: - Helpers

    @MainActor
    private static func launch(kind: String) -> XCUIApplication {
        let app = MsgrLaunch.app(arguments: [
            "-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "conversation",
            "-msgr-ui-test-notification-banner", kind,
        ])
        let probe = element("ui-test-notification-banner", in: app)
        XCTAssertTrue(probe.waitForExistence(timeout: UIWait.standard), "the banner seam never appeared")
        let allow = springboard.alerts.buttons["Allow"]
        for _ in 0 ..< 6 where probe.label == "waiting" {
            if allow.waitForExistence(timeout: UIWait.probe) {
                allow.tap()
            }
        }
        let settled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label != %@", "waiting"), object: probe)
        _ = XCTWaiter().wait(for: [settled], timeout: UIWait.standard)
        XCTAssertEqual(probe.label, "armed", "notification permission was not granted or the reaction was not stored")
        return app
    }

    /// Backgrounds the app and waits for the delivered banner whose text contains `body`; attaches it as evidence.
    @MainActor
    private static func deliveredBanner(
        containing body: String,
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> XCUIElement {
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: UIWait.standard), file: file, line: line)
        // The same query NotificationTapBannerUITests waits on: SpringBoard's banner view, or any element whose label
        // carries the copy.
        let banner = springboard.descendants(matching: .any).matching(
            NSPredicate(format: "identifier == %@ OR label CONTAINS %@", "NotificationShortLookView", body)
        ).firstMatch
        let appeared = banner.waitForExistence(timeout: UIWait.standard)
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "delivered-\(body)"
        attachment.lifetime = .keepAlways
        let label = appeared ? banner.label : "<none>"
        XCTContext.runActivity(named: "delivered notification: \(label)") { $0.add(attachment) }
        XCTAssertTrue(appeared, "no notification was delivered", file: file, line: line)
        XCTAssertTrue(label.contains(body), "the delivered notification reads '\(label)'", file: file, line: line)
        return banner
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
