import XCTest

/// MSGR-2.9-IOS AC5: Find contacts from New message over the scripted address book (`-msgr-ui-test-contacts`, no
/// Contacts framework, no network). The permission is asked for only after Continue; a denied permission offers Open
/// Settings and no Continue; choosing a match opens its conversation, headed by the contact's name (MSGR-2.12-IOS).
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
        let title = app.descendants(matching: .any).matching(identifier: "conversation-title").firstMatch
        XCTAssertTrue(
            title.waitForExistence(timeout: UIWait.standard),
            "choosing a match did not open its conversation"
        )
        // MSGR-2.12-IOS: the scripted contact has no profile name and no username, so the header reads its contact
        // name — never "Unknown". Waits on the label itself, bounded.
        let named = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", "Mara Okafor"),
            object: title
        )
        XCTAssertEqual(
            XCTWaiter().wait(for: [named], timeout: UIWait.standard),
            .completed,
            "the header read \(title.label), not the contact name"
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
