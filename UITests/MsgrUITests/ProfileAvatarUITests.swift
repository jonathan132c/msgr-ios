import XCTest

/// MSGR-2.15-IOS AC3 (+ its inverse): on the DEBUG seeded launch, a contact WITHOUT a profile picture
/// (`-msgr-ui-test-chats conversation`) shows the initials placeholder in the chat row and the conversation header,
/// and the screen opens without error; the same contact WITH a recorded picture (`conversation-avatar`,
/// `ConversationFixture.seedPeerAvatar`) shows the picture in BOTH places, the placeholder gone. Each tile's state is
/// its own identifier (`MsgrAvatarState`), so this asserts which rendering is on screen, not that an avatar exists.
/// Not AC1/AC2's proof: those need two clients against a local relay (scripts/profile-avatar-evidence.sh).
final class ProfileAvatarUITests: XCTestCase {
    private static let rowImage = "chat-row-mara-okafor-avatar-image"
    private static let rowInitials = "chat-row-mara-okafor-avatar-initials"
    private static let headerImage = "conversation-avatar-image"
    private static let headerInitials = "conversation-avatar-initials"

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testAContactWithoutAPictureShowsThePlaceholderAndTheConversationOpens() {
        let app = Self.launch(fixture: "conversation")

        let rowPlaceholder = Self.element(Self.rowInitials, in: app)
        XCTAssertTrue(rowPlaceholder.waitForExistence(timeout: 10), "the chat row drew no placeholder")
        XCTAssertFalse(Self.element(Self.rowImage, in: app).exists, "the row drew a picture the contact has not got")
        Self.screenshot("row-placeholder", app)

        Self.open(app)
        let title = Self.element("conversation-title", in: app)
        XCTAssertTrue(title.waitForExistence(timeout: 10), "the conversation never opened")
        XCTAssertEqual(title.label, "Mara Okafor")
        let headerPlaceholder = Self.element(Self.headerInitials, in: app)
        XCTAssertTrue(headerPlaceholder.waitForExistence(timeout: 5), "the header drew no placeholder")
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

        let rowPicture = Self.element(Self.rowImage, in: app)
        XCTAssertTrue(rowPicture.waitForExistence(timeout: 10), "the chat row drew no picture")
        XCTAssertFalse(Self.element(Self.rowInitials, in: app).exists, "the row still drew the placeholder")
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
        XCTAssertTrue(app.buttons["chat-row-mara-okafor"].waitForExistence(timeout: 10), "no chat row for Mara")
        return app
    }

    @MainActor
    private static func open(_ app: XCUIApplication) {
        app.buttons["chat-row-mara-okafor"].tap()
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
