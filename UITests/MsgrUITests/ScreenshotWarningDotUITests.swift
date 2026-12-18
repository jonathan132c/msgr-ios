import XCTest

/// MSGR-33.7-IOS AC4: the red "Allows screenshots" dot on the chat list, the conversation header, the contact profile
/// and Group info's member list, from a store SEEDED through the production write
/// (`-msgr-ui-test-chats screenshot-dot`: Mara's fetch recorded with `screenshotsAllowed: true`, so a broken snapshot
/// join fails here too). Each positive test reads the element's label and measures its frame against its avatar's
/// top-left corner; the negative test proves the group row, Note to Self and an unflagged member show none. Nothing
/// reaches a server; every wait is on the element's own state, bounded.
final class ScreenshotWarningDotUITests: XCTestCase {
    private static let label = "Allows screenshots"
    private static let tolerance: CGFloat = 0.5

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testChatListRowShowsTheDot() {
        let app = Self.launch()
        let row = app.buttons["chat-row-mara-okafor"]
        XCTAssertTrue(row.waitForExistence(timeout: UIWait.standard), "Mara's chat row never appeared")
        // MSGR-11.277-IOS: the dot is not a VoiceOver stop of its own: the row's one label names the flag, and no
        // element carries the dot's identifier. Where it is DRAWN (the tile's top-left, 12 pt) is measured on macOS by
        // ChatRowScreenshotDotAccessibilityTests.
        XCTAssertTrue(
            row.label.contains(Self.label), "the flagged peer's row label never names the flag: \(row.label)"
        )
        XCTAssertFalse(
            Self.element("chat-row-mara-okafor-screenshot-dot", in: app).exists,
            "the dot is a separate accessibility element"
        )
    }

    @MainActor
    func testConversationHeaderShowsTheDot() {
        let app = Self.launch()
        Self.openConversation(in: app)
        let avatar = Self.element("conversation-avatar-initials", in: app)
        let dot = Self.element("conversation-screenshot-dot", in: app)
        XCTAssertTrue(dot.waitForExistence(timeout: UIWait.standard), "the header shows no dot")
        XCTAssertEqual(dot.label, Self.label)
        XCTAssertTrue(avatar.exists, "the header's avatar is missing")
        XCTAssertEqual(dot.frame.minX, avatar.frame.minX, accuracy: Self.tolerance, "not at the avatar's left edge")
        XCTAssertEqual(dot.frame.minY, avatar.frame.minY, accuracy: Self.tolerance, "not at the avatar's top edge")
        XCTAssertEqual(dot.frame.width, 9, accuracy: Self.tolerance, "25 % of the 36 pt avatar")
    }

    @MainActor
    func testContactProfileShowsTheDot() {
        let app = Self.launch()
        Self.openConversation(in: app)
        Self.element("conversation-contact-profile", in: app).tap()
        XCTAssertTrue(
            Self.element("contact-profile-name", in: app).waitForExistence(timeout: UIWait.standard),
            "the header did not open the contact profile"
        )
        let avatar = Self.element("contact-profile-avatar-initials", in: app)
        let dot = Self.element("contact-profile-screenshot-dot", in: app)
        XCTAssertTrue(dot.waitForExistence(timeout: UIWait.standard), "the contact profile shows no dot")
        XCTAssertEqual(dot.label, Self.label)
        XCTAssertTrue(avatar.exists, "the profile's avatar is missing")
        XCTAssertEqual(dot.frame.minX, avatar.frame.minX, accuracy: Self.tolerance, "not at the avatar's left edge")
        XCTAssertEqual(dot.frame.minY, avatar.frame.minY, accuracy: Self.tolerance, "not at the avatar's top edge")
    }

    @MainActor
    func testGroupMemberListShowsTheDot() {
        let app = Self.openGroupInfo()
        let dot = Self.element("group-member-screenshot-dot-ines-vidal", in: app)
        XCTAssertTrue(dot.waitForExistence(timeout: UIWait.standard), "the flagged member shows no dot")
        XCTAssertEqual(dot.label, Self.label)
        let name = Self.element("group-member-name-ines-vidal", in: app)
        XCTAssertTrue(name.exists, "the member's name is missing")
        XCTAssertLessThan(dot.frame.maxX, name.frame.minX, "the dot is not on the tile left of the name")
        XCTAssertLessThanOrEqual(dot.frame.minY, name.frame.midY, "the dot is not at the tile's top")
    }

    @MainActor
    func testGroupRowAndUnflaggedMemberShowNoDot() {
        let app = Self.launch()
        XCTAssertTrue(
            app.buttons["chat-row-tenants-union-group"].waitForExistence(timeout: UIWait.standard),
            "the group's chat row never appeared"
        )
        let mara = app.buttons["chat-row-mara-okafor"]
        XCTAssertTrue(
            mara.waitForExistence(timeout: UIWait.standard) && mara.label.contains(Self.label),
            "the flagged row's label never named the flag, so the negative check below proves nothing: \(mara.label)"
        )
        XCTAssertFalse(
            app.buttons["chat-row-tenants-union-group"].label.contains(Self.label),
            "a group row's label names the flag"
        )
        // MSGR-11.277-IOS: a chat row's dot is no accessibility element, so whether the group row DRAWS one cannot be
        // observed here; the group row never carries the flag (ChatRowScreenshotDotAccessibilityTests). No chat-list
        // element is labelled exactly "Allows screenshots" any more (rows name it in their own label).
        XCTAssertEqual(
            app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", Self.label)).count,
            0,
            "a separate element is labelled Allows screenshots"
        )

        let members = Self.openGroupInfo()
        XCTAssertTrue(
            Self.element("group-member-name-priya-raman", in: members).waitForExistence(timeout: UIWait.standard),
            "the unflagged member is missing"
        )
        XCTAssertFalse(
            Self.element("group-member-screenshot-dot-priya-raman", in: members).exists,
            "an unflagged member drew the dot"
        )
        XCTAssertFalse(
            Self.element("group-member-screenshot-dot-you", in: members).exists,
            "this account's own row drew the dot"
        )
    }

    // MARK: - Helpers

    @MainActor
    private static func launch() -> XCUIApplication {
        MsgrLaunch.app(arguments: [
            "-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "screenshot-dot",
            "-msgr-ui-test-contact-profile", "known",
        ])
    }

    @MainActor
    private static func openConversation(in app: XCUIApplication) {
        let row = app.buttons["chat-row-mara-okafor"]
        XCTAssertTrue(row.waitForExistence(timeout: UIWait.standard), "Mara's chat row never appeared")
        row.tap()
        XCTAssertTrue(
            element("conversation-contact-profile", in: app).waitForExistence(timeout: UIWait.standard),
            "the conversation never opened"
        )
    }

    @MainActor
    private static func openGroupInfo() -> XCUIApplication {
        let app = launch()
        let row = app.buttons["chat-row-tenants-union-group"]
        XCTAssertTrue(row.waitForExistence(timeout: UIWait.standard), "the group's chat row never appeared")
        row.tap()
        let header = element("conversation-group-info", in: app)
        XCTAssertTrue(header.waitForExistence(timeout: UIWait.standard), "the group conversation never opened")
        header.tap()
        XCTAssertTrue(
            element("group-name", in: app).waitForExistence(timeout: UIWait.standard),
            "Group info never opened"
        )
        return app
    }

    @MainActor
    private static func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }
}
