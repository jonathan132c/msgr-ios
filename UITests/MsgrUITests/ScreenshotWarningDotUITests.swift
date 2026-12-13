import XCTest

/// MSGR-33.7-IOS AC4: the red screenshot warning dot on the four surfaces the ticket names, against a SEEDED store. The
/// DEBUG-only `-msgr-ui-test-screenshot-warning` argument writes Mara and Ines Vidal as peers whose primary devices
/// allow screenshots through the production `PeerProfileStore.recordFetch`, and Group info's roster is then read from
/// that store — so the flag travels store → snapshot → view exactly as live. Each test asserts PRESENCE (the element
/// exists and reads "Allows screenshots") and, separately, MEASURED POSITION (the dot's top-left on the tile's).
/// Nothing here reaches a server. Screenshots are attached for each surface.
///
/// The sizes below are `MsgrMetric`'s (a UI-test target cannot import it): the chat row's screen padding 20 pt and
/// 48 pt tile, the header's 36 pt tile; the dot is 25 % of the tile, at least 8 pt (so 12 / 9 / 24 / 10 pt).
final class ScreenshotWarningDotUITests: XCTestCase {
    private static let label = "Allows screenshots"
    private static let conversationID = "mara-okafor"
    private static let groupRow = "chat-row-tenants-union-group"

    override func setUp() {
        continueAfterFailure = false
    }

    // MARK: - The four surfaces

    /// 4.1 The chat list row. Its tile is hidden from accessibility (the row is one stop), so the dot is checked
    /// against the row: 20 pt in from the leading edge, level with the tile's top (the row's middle less half the
    /// 48 pt tile).
    @MainActor
    func testTheChatListRowShowsTheDotAtTheTopLeftOfItsTile() {
        let app = Self.launchConversation(seeded: true)
        let row = app.buttons["chat-row-\(Self.conversationID)"]
        XCTAssertTrue(row.waitForExistence(timeout: UIWait.standard), "Mara's chat row never appeared")

        let dot = Self.element("chat-row-\(Self.conversationID)-screenshot-warning", in: app)
        XCTAssertTrue(dot.waitForExistence(timeout: UIWait.standard), "the chat row shows no warning dot")
        XCTAssertEqual(dot.label, Self.label)
        XCTAssertEqual(dot.frame.minX, row.frame.minX + 20, accuracy: 1.5, "the dot is not at the tile's left edge")
        XCTAssertEqual(dot.frame.minY, row.frame.midY - 24, accuracy: 1.5, "the dot is not at the tile's top edge")
        XCTAssertEqual(dot.frame.width, 12, accuracy: 1.5, "the dot is not 25 % of the 48 pt tile")
        XCTAssertEqual(dot.frame.height, dot.frame.width, accuracy: 0.5)
        Self.attach(app, named: "chat-list", to: self)
    }

    /// 4.2 The conversation header: the dot's origin is the tile's origin and it is 25 % of the 36 pt tile.
    @MainActor
    func testTheConversationHeaderShowsTheDotAtTheTopLeftOfItsTile() {
        let app = Self.openConversation(seeded: true)

        let tile = Self.element("conversation-avatar-initials", in: app)
        XCTAssertTrue(tile.waitForExistence(timeout: UIWait.standard), "the header's tile never appeared")
        let dot = Self.element("conversation-screenshot-warning", in: app)
        XCTAssertTrue(dot.waitForExistence(timeout: UIWait.standard), "the header shows no warning dot")
        XCTAssertEqual(dot.label, Self.label)
        XCTAssertEqual(dot.frame.minX, tile.frame.minX, accuracy: 1.5)
        XCTAssertEqual(dot.frame.minY, tile.frame.minY, accuracy: 1.5)
        XCTAssertEqual(dot.frame.width, max(8, 0.25 * tile.frame.width), accuracy: 1.5)
        Self.attach(app, named: "conversation-header", to: self)
    }

    /// 4.3 The contact profile, one tap on the header's name block: the same measurement on its large tile.
    @MainActor
    func testTheContactProfileShowsTheDotAtTheTopLeftOfItsTile() {
        let app = Self.openContactProfile(seeded: true)

        let tile = Self.element("contact-profile-avatar-initials", in: app)
        XCTAssertTrue(tile.waitForExistence(timeout: UIWait.standard), "the contact profile's tile never appeared")
        let dot = Self.element("contact-profile-screenshot-warning", in: app)
        XCTAssertTrue(dot.waitForExistence(timeout: UIWait.standard), "the contact profile shows no warning dot")
        XCTAssertEqual(dot.label, Self.label)
        XCTAssertEqual(dot.frame.minX, tile.frame.minX, accuracy: 1.5)
        XCTAssertEqual(dot.frame.minY, tile.frame.minY, accuracy: 1.5)
        XCTAssertEqual(dot.frame.width, max(8, 0.25 * tile.frame.width), accuracy: 1.5)
        Self.attach(app, named: "contact-profile", to: self)
    }

    /// 4.4 Group info's member list, read from the seeded store: exactly one member carries the dot — Ines Vidal, whose
    /// row (`group-member-<id>`, an opaque store id) reads her name — and the You row, whose Block screenshots is on,
    /// carries none.
    @MainActor
    func testTheGroupMemberListShowsTheDotOnlyOnTheFlaggedMember() {
        let app = Self.openGroupInfo(seeded: true)

        let dots = Self.warningDots(in: app, prefix: "group-member-")
        XCTAssertTrue(dots.firstMatch.waitForExistence(timeout: UIWait.standard), "the member list shows no dot")
        XCTAssertEqual(dots.count, 1, "exactly one member allows screenshots")
        let dot = dots.firstMatch
        XCTAssertEqual(dot.label, Self.label)
        let rowIdentifier = dot.identifier.replacingOccurrences(of: "-screenshot-warning", with: "")
        let row = Self.element(rowIdentifier, in: app)
        XCTAssertTrue(row.exists, "the dot's owning row \(rowIdentifier) is missing")
        XCTAssertTrue(row.label.contains("Ines Vidal"), "the dot is on \(row.label), not on Ines Vidal")
        XCTAssertFalse(row.frame.isEmpty)
        XCTAssertGreaterThanOrEqual(dot.frame.minX, row.frame.minX, "the dot sits outside its row")
        XCTAssertLessThan(dot.frame.minX, row.frame.minX + 40, "the dot is not on the leading tile")
        // The count above is the You row's negative: this account's Block screenshots is on, and it is a member too.
        let you = Self.element("group-member-name-\(rowIdentifier.dropFirst("group-member-".count))", in: app)
        XCTAssertNotEqual(you.label, "You", "the dot is on the You row")
        Self.attach(app, named: "group-members", to: self)
    }

    // MARK: - Negative controls

    /// The same conversation fixture WITHOUT the seeding argument: none of the three conversation surfaces has a dot.
    @MainActor
    func testWithoutTheSeedingNoConversationSurfaceShowsADot() {
        let app = Self.launchConversation(seeded: false)
        XCTAssertTrue(app.buttons["chat-row-\(Self.conversationID)"].waitForExistence(timeout: UIWait.standard))
        XCTAssertEqual(Self.warningDots(in: app, prefix: "").count, 0, "the chat list shows a dot")

        app.buttons["chat-row-\(Self.conversationID)"].tap()
        XCTAssertTrue(Self.element("conversation-avatar-initials", in: app).waitForExistence(timeout: UIWait.standard))
        XCTAssertEqual(Self.warningDots(in: app, prefix: "").count, 0, "the header shows a dot")

        Self.element("conversation-contact-profile", in: app).tap()
        let tile = Self.element("contact-profile-avatar-initials", in: app)
        XCTAssertTrue(tile.waitForExistence(timeout: UIWait.standard))
        XCTAssertEqual(Self.warningDots(in: app, prefix: "").count, 0, "the contact profile shows a dot")
        Self.attach(app, named: "negative-conversation", to: self)
    }

    /// The group fixture without the seeding argument: no member carries a dot.
    @MainActor
    func testWithoutTheSeedingNoGroupMemberShowsADot() {
        let app = Self.openGroupInfo(seeded: false)
        XCTAssertTrue(Self.element("group-member-name-ines-vidal", in: app).waitForExistence(timeout: UIWait.standard))
        XCTAssertEqual(Self.warningDots(in: app, prefix: "").count, 0, "a member shows a dot")
        Self.attach(app, named: "negative-group", to: self)
    }

    // MARK: - Navigation

    @MainActor
    private static func launchConversation(seeded: Bool) -> XCUIApplication {
        var arguments = ["-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "conversation"]
        if seeded {
            arguments += ["-msgr-ui-test-screenshot-warning"]
        }
        return MsgrLaunch.app(arguments: arguments)
    }

    @MainActor
    private static func openConversation(seeded: Bool) -> XCUIApplication {
        let app = launchConversation(seeded: seeded)
        let row = app.buttons["chat-row-\(conversationID)"]
        XCTAssertTrue(row.waitForExistence(timeout: UIWait.standard), "Mara's chat row never appeared")
        row.tap()
        return app
    }

    @MainActor
    private static func openContactProfile(seeded: Bool) -> XCUIApplication {
        let app = openConversation(seeded: seeded)
        let header = element("conversation-contact-profile", in: app)
        XCTAssertTrue(header.waitForExistence(timeout: UIWait.standard), "the conversation never opened")
        header.tap()
        return app
    }

    @MainActor
    private static func openGroupInfo(seeded: Bool) -> XCUIApplication {
        var arguments = ["-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "group"]
        if seeded {
            arguments += ["-msgr-ui-test-screenshot-warning"]
        }
        let app = MsgrLaunch.app(arguments: arguments)
        let row = app.buttons[groupRow]
        XCTAssertTrue(row.waitForExistence(timeout: UIWait.standard), "the group's chat row never appeared")
        row.tap()
        let header = element("conversation-group-info", in: app)
        XCTAssertTrue(header.waitForExistence(timeout: UIWait.standard), "the group conversation never opened")
        header.tap()
        let name = element("group-name", in: app)
        XCTAssertTrue(name.waitForExistence(timeout: UIWait.standard), "Group info never opened")
        return app
    }

    // MARK: - Queries

    @MainActor
    private static func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    /// Every element whose identifier is `<prefix>…-screenshot-warning`.
    @MainActor
    private static func warningDots(in app: XCUIApplication, prefix: String) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND identifier ENDSWITH %@",
            prefix,
            "-screenshot-warning"
        ))
    }

    @MainActor
    private static func attach(_ app: XCUIApplication, named name: String, to test: XCTestCase) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "screenshot-warning-\(name)"
        attachment.lifetime = .keepAlways
        test.add(attachment)
    }
}
