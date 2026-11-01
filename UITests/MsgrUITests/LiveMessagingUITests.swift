import XCTest

/// Opt-in, real-account test. No fixture launch arguments, fake keychain, or mocked transport.
final class LiveMessagingUITests: XCTestCase {
    @MainActor
    func testLiveDeviceConversation() throws {
        guard let peer = ProcessInfo.processInfo.environment["MSGR_LIVE_PEER"] else {
            throw XCTSkip("Set MSGR_LIVE_PEER in the test runner to a disposable live peer username")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        let newMessage = app.buttons["chats-new-message"]
        XCTAssertTrue(newMessage.waitForExistence(timeout: 20), "Register and unlock this device before the live test")
        newMessage.tap()
        let field = app.textFields["new-message-username"]
        XCTAssertTrue(
            field.waitForExistence(timeout: UIWait.standard),
            "New-message button frame: \(newMessage.frame); fields: "
                + app.textFields.allElementsBoundByIndex.map(\.identifier).joined(separator: ",")
        )
        field.tap()
        field.typeText(peer)
        app.buttons["new-message-find"].tap()
        let composer = app.textViews["conversation-composer"].exists
            ? app.textViews["conversation-composer"]
            : app.textFields["conversation-composer"]
        XCTAssertTrue(composer.waitForExistence(timeout: 10))
        composer.tap()
        composer.typeText("iphone-device-live")
        app.buttons["conversation-send"].tap()
        let reply = app.staticTexts.matching(NSPredicate(format: "label == %@", "android-to-iphone-live")).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 90), "The real Android peer's reply never appeared")
    }
}
