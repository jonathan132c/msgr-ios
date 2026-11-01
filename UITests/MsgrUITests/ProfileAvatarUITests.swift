import XCTest

/// MSGR-2.15-IOS AC3 (+ its inverse): on the DEBUG seeded launch, a contact WITHOUT a profile picture
/// (`-msgr-ui-test-chats conversation`) shows the initials placeholder in the chat row and the conversation header,
/// and the screen opens without error; the same contact WITH a recorded picture (`conversation-avatar`,
/// `ConversationFixture.seedPeerAvatar`) shows the picture in BOTH places, the placeholder gone. The header tile's
/// state is its own identifier (`MsgrAvatarState`); the row's tile is hidden from VoiceOver (one stop per row) and its
/// decoded state is read into the row's own label (", profile picture"). Both assert which rendering is on screen,
/// not that an avatar exists. Not AC1/AC2's proof: those need two clients against a local relay
/// (scripts/profile-avatar-evidence.sh).
final class ProfileAvatarUITests: XCTestCase {
    private static let row = "chat-row-mara-okafor"
    private static let rowPictureSuffix = ", profile picture"
    private static let headerImage = "conversation-avatar-image"
    private static let headerInitials = "conversation-avatar-initials"

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testAContactWithoutAPictureShowsThePlaceholderAndTheConversationOpens() {
        let app = Self.launch(fixture: "conversation")

        let row = app.buttons[Self.row]
        XCTAssertFalse(row.label.hasSuffix(Self.rowPictureSuffix), "the row drew a picture the contact has not got")
        Self.screenshot("row-placeholder", app)

        Self.open(app)
        let title = Self.element("conversation-title", in: app)
        XCTAssertTrue(title.waitForExistence(timeout: 10), "the conversation never opened")
        XCTAssertEqual(title.label, "Mara Okafor")
        let headerPlaceholder = Self.element(Self.headerInitials, in: app)
        XCTAssertTrue(headerPlaceholder.waitForExistence(timeout: UIWait.standard), "the header drew no placeholder")
        XCTAssertEqual(headerPlaceholder.label, "Mara Okafor, no profile picture")
        XCTAssertFalse(Self.element(Self.headerImage, in: app).exists)
        XCTAssertGreaterThan(headerPlaceholder.frame.width, 0, "the placeholder has no size")
        // The screen is usable, not an error state: the composer is there.
        XCTAssertTrue(
            app.textViews["conversation-composer"].exists || app.textFields["conversation-composer"].exists,
            "no composer: the conversation did not render"
        )
        Self.screenshot("header-placeholder", app)
    }

    @MainActor
    func testAContactWithAPictureShowsItInTheRowAndTheHeader() {
        let app = Self.launch(fixture: "conversation-avatar")

        let row = app.buttons[Self.row]
        let drawn = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label ENDSWITH %@", Self.rowPictureSuffix),
            object: row
        )
        XCTAssertEqual(XCTWaiter().wait(for: [drawn], timeout: 10), .completed, "the chat row drew no picture")
        Self.screenshot("row-picture", app)

        Self.open(app)
        let headerPicture = Self.element(Self.headerImage, in: app)
        XCTAssertTrue(headerPicture.waitForExistence(timeout: 10), "the header drew no picture")
        XCTAssertEqual(headerPicture.label, "Mara Okafor, profile picture")
        XCTAssertFalse(Self.element(Self.headerInitials, in: app).exists, "the header still drew the placeholder")
        Self.screenshot("header-picture", app)
    }

    @MainActor
    private static func launch(fixture: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", fixture]
        app.launch()
        XCTAssertTrue(app.buttons[row].waitForExistence(timeout: 10), "no chat row for Mara")
        return app
    }

    @MainActor
    private static func open(_ app: XCUIApplication) {
        app.buttons[row].tap()
    }

    @MainActor
    private static func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    @MainActor
    private static func screenshot(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "profile-avatar-\(name)"
        attachment.lifetime = .keepAlways
        XCTContext.runActivity(named: name) { $0.add(attachment) }
    }
}
