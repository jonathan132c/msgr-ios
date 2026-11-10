import XCTest

/// MSGR-18.5-IOS: the private nickname on the DEBUG-only seeded contact-profile launch (`-msgr-ui-test-chats
/// conversation -msgr-ui-test-contact-profile known`: Mara Okafor's decrypted profile name and username, and the
/// storage-backed `UITestConversationMessaging`, whose `setNickname` writes the store every screen observes). Nothing
/// here reaches a server. Every assertion reads the measured label TEXT, never mere existence; every wait is on the
/// element's own state, bounded.
final class ContactProfileNicknameUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    /// AC2: saving "Mars" retitles the profile, the conversation header and the chat-list row, the line under the
    /// title names the profile name, and Remove nickname brings "Mara Okafor" back on all three.
    @MainActor
    func testSavingAndRemovingANicknameRetitlesEverySurface() {
        let app = Self.launch()
        Self.openProfile(in: app)
        let row = Self.element("contact-profile-nickname", in: app)
        XCTAssertTrue(row.waitForExistence(timeout: UIWait.standard), "no Nickname row")
        XCTAssertEqual(row.label, "Add nickname")
        XCTAssertGreaterThanOrEqual(row.frame.height, 44)

        row.tap()
        let field = Self.field(in: app)
        XCTAssertEqual(Self.element("contact-profile-nickname-sheet-title", in: app).label, "Nickname for Mara Okafor")
        field.tap()
        field.typeText("Mars")
        let save = app.buttons["contact-profile-nickname-save"]
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: save)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: UIWait.standard), .completed, "Save remains disabled")
        save.tap()

        let name = Self.element("contact-profile-name", in: app)
        Self.wait(for: name, label: "Mars", "the profile title never read Mars")
        let subtitle = Self.element("contact-profile-nickname-subtitle", in: app)
        XCTAssertTrue(subtitle.waitForExistence(timeout: UIWait.standard), "no line under the title")
        XCTAssertEqual(subtitle.label, "Nickname · profile name Mara Okafor")
        Self.wait(for: row, label: "Nickname: Mars", "the Nickname row never read Nickname: Mars")
        Self.assertConversationAndChatList(read: "Mars", in: app)

        // Remove nickname: back to the profile, then all three read the profile name again.
        Self.openProfile(in: app)
        Self.element("contact-profile-nickname", in: app).tap()
        let remove = app.buttons["contact-profile-nickname-remove"]
        XCTAssertTrue(remove.waitForExistence(timeout: UIWait.standard), "no Remove nickname while one is set")
        remove.tap()
        Self.wait(for: Self.element("contact-profile-name", in: app), label: "Mara Okafor", "the title never fell back")
        XCTAssertTrue(
            Self.element("contact-profile-nickname-subtitle", in: app).waitForNonExistence(timeout: UIWait.standard),
            "the nickname line stayed after removal"
        )
        Self.assertConversationAndChatList(read: "Mara Okafor", in: app)
    }

    /// AC3: typing 33 characters leaves 32 in the field and the counter at 32/32; a field of only spaces cannot be
    /// saved.
    @MainActor
    func testTheFieldCapsAtThirtyTwoAndSpacesCannotBeSaved() {
        let app = Self.launch()
        Self.openProfile(in: app)
        Self.element("contact-profile-nickname", in: app).tap()
        let field = Self.field(in: app)
        let counter = Self.element("contact-profile-nickname-counter", in: app)
        XCTAssertEqual(counter.label, "0/32")

        field.tap()
        let typed = String(repeating: "a", count: 33)
        field.typeText(typed)

        Self.wait(for: counter, label: "32/32", "the counter does not read 32/32")
        XCTAssertEqual(field.value as? String, String(repeating: "a", count: 32), "the field holds more than 32")

        // Clear it, then type only spaces: Save nickname is disabled.
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 32))
        Self.wait(for: counter, label: "0/32", "the field never cleared")
        field.typeText("     ")
        Self.wait(for: counter, label: "5/32", "the spaces were not typed")
        let save = app.buttons["contact-profile-nickname-save"]
        let disabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == false"), object: save)
        XCTAssertEqual(XCTWaiter.wait(for: [disabled], timeout: UIWait.standard), .completed, "spaces can be saved")
    }

    @MainActor
    func testAnUnknownContactStillOffersTheNicknameRow() {
        let app = Self.launch(fixture: "unknown")
        Self.openProfile(in: app)
        let row = Self.element("contact-profile-nickname", in: app)
        XCTAssertTrue(row.waitForExistence(timeout: UIWait.standard))
        XCTAssertEqual(row.label, "Add nickname")
        XCTAssertFalse(Self.element("contact-profile-profile-name", in: app).exists)
        XCTAssertFalse(Self.element("contact-profile-username", in: app).exists)
        row.tap()
        _ = Self.field(in: app)
        XCTAssertFalse(app.buttons["contact-profile-nickname-save"].isEnabled)
        XCTAssertFalse(app.buttons["contact-profile-nickname-remove"].exists)
    }

    // MARK: - Helpers

    @MainActor
    private static func launch(fixture: String = "known") -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += [
            "-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "conversation",
            "-msgr-ui-test-contact-profile", fixture,
        ]
        app.launch()
        return app
    }

    /// From the chat list (or the conversation) to the contact profile.
    @MainActor
    private static func openProfile(in app: XCUIApplication) {
        let header = element("conversation-contact-profile", in: app)
        if !header.exists {
            let row = app.buttons["chat-row-mara-okafor"]
            XCTAssertTrue(row.waitForExistence(timeout: 10), "Mara's chat row never appeared")
            row.tap()
        }
        XCTAssertTrue(header.waitForExistence(timeout: 10), "the conversation never opened")
        header.tap()
        XCTAssertTrue(
            element("contact-profile-name", in: app).waitForExistence(timeout: UIWait.standard),
            "the header did not open the contact profile"
        )
    }

    @MainActor
    private static func field(in app: XCUIApplication) -> XCUIElement {
        let field = app.textFields["contact-profile-nickname-field"]
        XCTAssertTrue(field.waitForExistence(timeout: UIWait.standard), "the nickname sheet never opened")
        return field
    }

    /// The profile's Back to the conversation (its header title), then Back to chats (the row's name).
    @MainActor
    private static func assertConversationAndChatList(read name: String, in app: XCUIApplication) {
        let back = app.buttons["contact-profile-back"]
        XCTAssertTrue(back.waitForExistence(timeout: UIWait.standard))
        back.tap()
        let title = element("conversation-title", in: app)
        XCTAssertTrue(title.waitForExistence(timeout: UIWait.standard), "Back did not return to the conversation")
        wait(for: title, label: name, "the conversation header does not read \(name)")
        app.buttons["conversation-back"].tap()
        let row = app.buttons["chat-row-mara-okafor"]
        XCTAssertTrue(row.waitForExistence(timeout: UIWait.standard), "Back did not return to the chat list")
        // A chat row is ONE VoiceOver stop: its label is <name>, <time>[, <n> unread]. Compare the complete name
        // component, so a prefix such as "Mars rover" cannot satisfy the required "Mars" label text.
        let predicate = NSPredicate { object, _ in
            guard let element = object as? XCUIElement else { return false }
            return element.label.components(separatedBy: ",").first == name
        }
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: row)
        XCTAssertEqual(
            XCTWaiter.wait(for: [expectation], timeout: UIWait.standard),
            .completed,
            "the chat-list row reads \(row.label), not \(name)"
        )
        XCTAssertEqual(row.label.components(separatedBy: ",").first, name)
    }

    @MainActor
    private static func wait(for element: XCUIElement, label: String, _ message: String) {
        let predicate = NSPredicate(format: "label == %@", label)
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: UIWait.standard), .completed, message)
    }

    @MainActor
    private static func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }
}
