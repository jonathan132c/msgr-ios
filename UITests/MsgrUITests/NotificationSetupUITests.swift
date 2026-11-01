import XCTest

/// MSGR-2.9-IOS AC7: Settings → Notifications against the REAL system permission — the authorizer is not stubbed in a
/// UI-test launch. On a simulator where msgr was never asked, Turn on notifications shows the system prompt, the test
/// accepts it on SpringBoard, and the screen reports On. Where an earlier run already decided, the screen must report
/// that decision (On without a button, or Off with Open Settings) and never offer a prompt that cannot appear. Reset
/// the simulator (`xcrun simctl erase`) to exercise the prompt branch again.
final class NotificationSetupUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testTheSetupEntryRequestsTheRealPromptOrReportsTheDecidedState() {
        let app = XCUIApplication()
        app.launchArguments += ["-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "empty"]
        app.launch()
        XCTAssertTrue(app.staticTexts["title-chats"].waitForExistence(timeout: 10), "Chats never appeared")
        XCTAssertFalse(Self.springboardAlert().waitForExistence(timeout: 2), "launch alone showed a permission prompt")

        app.tabBars.buttons["tab-settings"].tap()
        let row = app.buttons["settings-row-notifications"]
        XCTAssertTrue(row.waitForExistence(timeout: UIWait.standard), "the Notifications row never appeared")
        XCTAssertGreaterThanOrEqual(row.frame.height, 44)
        row.tap()
        XCTAssertTrue(
            app.staticTexts["title-notifications"].waitForExistence(timeout: UIWait.standard),
            "Notifications never opened"
        )

        let status = app.descendants(matching: .any).matching(identifier: "notifications-status").firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: UIWait.standard))
        let settled = NSPredicate(format: "value != %@", "Checking…")
        expectation(for: settled, evaluatedWith: status)
        waitForExpectations(timeout: UIWait.standard)
        // MSGR-4.10-IOS: the "Show message text" switch row, at least 44 pt tall.
        let preview = app.descendants(matching: .any).matching(identifier: "notifications-show-message-text").firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: UIWait.standard), "Show message text never appeared")
        XCTAssertGreaterThanOrEqual(preview.frame.height, 44)
        let action = app.buttons["notifications-action"]

        switch status.value as? String {
        case "Not set up":
            XCTAssertEqual(action.label, "Turn on notifications")
            action.tap()
            let allow = Self.springboardAlert().buttons["Allow"]
            XCTAssertTrue(allow.waitForExistence(timeout: 10), "the system notification prompt never appeared")
            allow.tap()
            let on = NSPredicate(format: "value == %@", "On")
            expectation(for: on, evaluatedWith: status)
            waitForExpectations(timeout: 10)
            XCTAssertFalse(action.exists, "an authorized state still offers an action")
        case "On":
            XCTAssertFalse(action.exists, "an authorized state offered another prompt")
        case "Off":
            XCTAssertEqual(action.label, "Open Settings")
            let detail = app.staticTexts["notifications-detail"].label.lowercased()
            XCTAssertFalse(detail.contains("prompt"), "denied copy promised a prompt")
        default:
            XCTFail("unexpected notification status \(String(describing: status.value))")
        }
    }

    @MainActor
    private static func springboardAlert() -> XCUIElement {
        XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
    }
}
