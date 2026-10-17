import XCTest

final class ConversationScrollingUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testOpeningAndRepeatedSendsKeepLatestMessageAboveComposer() {
        let app = XCUIApplication()
        app.launchArguments += [
            "-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "conversation", "-msgr-ui-test-scroll",
        ]
        app.launch()
        let row = app.buttons["chat-row-mara-okafor"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        let history = app.staticTexts["message-body-scroll-history-59"]
        assertVisible(history, in: app, note: "opening a long conversation")
        let composer = app.textViews["conversation-composer"].exists
            ? app.textViews["conversation-composer"] : app.textFields["conversation-composer"]
        composer.tap()
        XCTAssertTrue(
            app.keyboards.firstMatch.waitForExistence(timeout: 5),
            "the scrolling regression must exercise the software keyboard"
        )
        assertVisible(history, in: app, note: "opening the keyboard")
        for index in 0 ..< 3 {
            let text = "Scroll sent \(index)"
            composer.typeText(text)
            app.buttons["conversation-send"].tap()
            let message = app.staticTexts.matching(NSPredicate(format: "label == %@", text)).firstMatch
            assertVisible(message, in: app, note: "send \(index + 1)")
        }
        app.buttons["conversation-back"].tap()
        row.tap()
        let last = app.staticTexts.matching(NSPredicate(format: "label == %@", "Scroll sent 2")).firstMatch
        assertVisible(last, in: app, note: "reopening the conversation")
    }

    @MainActor
    private func assertVisible(_ message: XCUIElement, in app: XCUIApplication, note: String) {
        let composer = app.otherElements["conversation-composer-bar"]
        let list = app.scrollViews["conversation-messages"]
        let visible = NSPredicate { _, _ in
            guard message.exists, list.exists else { return false }
            let frame = message.frame
            return frame.height > 0 && frame.minY >= list.frame.minY - 1
                && frame.maxY <= list.frame.maxY + 1 && message.isHittable
                && (!composer.exists || frame.maxY <= composer.frame.minY + 1)
        }
        let result = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: visible, object: nil)], timeout: 8)
        XCTAssertEqual(
            result, .completed,
            "latest message is offscreen after \(note): message=\(message.frame), list=\(list.frame), "
                + "composer=\(composer.exists ? composer.frame : .zero), hittable=\(message.isHittable)"
        )
    }
}
