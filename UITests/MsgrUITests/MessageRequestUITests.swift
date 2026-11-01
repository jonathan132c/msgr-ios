import XCTest

/// MSGR-5.7-IOS AC4: message requests on the DEBUG-only seeded launch (`-msgr-ui-test-chats artboard`, whose one
/// pending request is `ChatListFixture.requestID`), with no-op messaging. Nothing here reaches a server.
final class MessageRequestUITests: XCTestCase {
    private static let requestID = "request-unknown"

    override func setUp() {
        continueAfterFailure = false
    }

    /// The pending request is not a row of the All list; its request row opens the Message requests list, and the
    /// request opens with Accept / Block / Report in the composer's place (no composer, so nothing can be typed or
    /// sent to a stranger).
    @MainActor
    func testTheRequestRowOpensTheRequestsListAndTheRequestShowsAcceptBlockReport() {
        let app = XCUIApplication()
        app.launchArguments += ["-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "artboard"]
        app.launch()
        let requestRow = app.buttons["chats-message-request"]
        XCTAssertTrue(requestRow.waitForExistence(timeout: 10), "the request row is missing")
        XCTAssertTrue(app.buttons["chat-row-mara-okafor"].exists, "the chat list did not load")
        XCTAssertFalse(app.buttons["chat-row-\(Self.requestID)"].exists, "a request is listed with the chats")

        requestRow.tap()

        XCTAssertTrue(
            app.staticTexts["title-message-requests"].waitForExistence(timeout: UIWait.standard),
            "no requests list"
        )
        let request = app.buttons["chat-row-\(Self.requestID)"]
        XCTAssertTrue(request.waitForExistence(timeout: UIWait.standard), "the request is not in the requests list")
        request.tap()

        let sheet = app.descendants(matching: .any).matching(identifier: "conversation-request-sheet").firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: UIWait.standard), "no Accept / Block / Report")
        for identifier in ["conversation-request-accept", "conversation-request-block", "conversation-request-report"] {
            let button = app.buttons[identifier]
            XCTAssertTrue(button.exists, identifier)
            XCTAssertGreaterThanOrEqual(button.frame.height, 44, identifier)
        }
        XCTAssertFalse(app.textViews["conversation-composer"].exists || app.textFields["conversation-composer"].exists)
    }
}
