import XCTest

/// MSGR-2.9-IOS AC5: Find contacts from New message over the scripted address book (`-msgr-ui-test-contacts`, no
/// Contacts framework, no network). The permission is asked for only after Continue; a denied permission offers Open
/// Settings and no Continue; choosing a match opens its conversation.
final class FindContactsUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    private static func openFindContacts(_ mode: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += [
            "-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "empty", "-msgr-ui-test-contacts", mode,
        ]
        app.launch()
        XCTAssertTrue(app.staticTexts["title-chats"].waitForExistence(timeout: 10), "Chats never appeared")
        app.buttons["chats-new-message"].tap()
        let entry = app.buttons["new-message-find-contacts"]
        XCTAssertTrue(entry.waitForExistence(timeout: UIWait.standard), "New message offers no Find contacts")
        XCTAssertGreaterThanOrEqual(entry.frame.height, 44)
        entry.tap()
        return app
    }

    @MainActor
    func testContinueIsTheOnlyWayInAndAMatchOpensItsConversation() {
        let app = Self.openFindContacts("fixture")
        let proceed = app.buttons["find-contacts-continue"]
        XCTAssertTrue(proceed.waitForExistence(timeout: UIWait.standard), "the explanation never offered Continue")
        XCTAssertFalse(app.buttons["find-contacts-row"].exists, "contacts were read before Continue")
        proceed.tap()

        let row = app.buttons["find-contacts-row"]
        XCTAssertTrue(row.waitForExistence(timeout: UIWait.standard), "no match was listed")
        XCTAssertTrue(row.label.contains("Mara Okafor"))
        XCTAssertGreaterThanOrEqual(row.frame.height, 44)
        row.tap()
        XCTAssertTrue(
            app.descendants(matching: .any).matching(identifier: "conversation-title").firstMatch
                .waitForExistence(timeout: UIWait.standard),
            "choosing a match did not open its conversation"
        )
    }

    @MainActor
    func testDeniedOffersOpenSettingsAndNoPrompt() {
        let app = Self.openFindContacts("denied")
        XCTAssertTrue(
            app.buttons["find-contacts-settings"].waitForExistence(timeout: UIWait.standard),
            "denied offers no Settings"
        )
        XCTAssertFalse(app.buttons["find-contacts-continue"].exists, "denied offered a prompt")
        let explanation = app.staticTexts["find-contacts-explanation"].label
        XCTAssertTrue(explanation.contains("username"), "messaging by username is not offered")
    }
}
