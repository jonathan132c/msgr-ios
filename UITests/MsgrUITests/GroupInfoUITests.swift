import XCTest

/// MSGR-6.3-IOS AC5: the Group info screen against the Group artboard (design/msgr/Group.dc.html), on the DEBUG-only
/// seeded launch: an in-memory keychain holding a registration, a throwaway encrypted database seeded with the
/// "Tenants Union" group conversation (`-msgr-ui-test-chats group`, `GroupInfoFixture`) and the in-memory artboard
/// group behind the info screen (`FixtureGroupManaging`). Opening it from the chat row and the conversation header
/// proves the navigation. Nothing here reaches a server.
final class GroupInfoUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testTheSeededGroupShowsTheArtboardsValues() {
        let app = Self.openGroupInfo()

        let name = Self.element("group-name", in: app)
        XCTAssertEqual(name.label, "Tenants Union")
        let memberLine = Self.element("group-member-line", in: app)
        XCTAssertTrue(memberLine.waitForExistence(timeout: UIWait.standard), "no member line")
        XCTAssertEqual(memberLine.label, "248 members · Building updates and meeting notes")

        let permissions = [
            ("group-permission-edit-info", "Edit group info", "Admins only"),
            ("group-permission-add-members", "Add members", "All members"),
            ("group-permission-send-messages", "Send messages", "All members"),
            ("group-permission-pin-messages", "Pin messages", "Admins only"),
        ]
        var previousY = -CGFloat.greatestFiniteMagnitude
        for (identifier, title, value) in permissions {
            let row = Self.element(identifier, in: app)
            XCTAssertTrue(row.waitForExistence(timeout: UIWait.standard), "\(identifier) is missing")
            XCTAssertEqual(row.label, title)
            XCTAssertEqual(row.value as? String, value, identifier)
            XCTAssertGreaterThan(row.frame.minY, previousY, "\(identifier) is out of the artboard's order")
            XCTAssertGreaterThanOrEqual(row.frame.height, 44, identifier)
            previousY = row.frame.minY
        }

        let invite = Self.element("group-invite-link", in: app)
        XCTAssertTrue(invite.exists, "no Invite link row")
        XCTAssertEqual(invite.label, "Invite link")
        XCTAssertEqual(invite.value as? String, "Admin approval on")
        let timer = Self.element("group-disappearing", in: app)
        XCTAssertTrue(timer.exists, "no Disappearing messages row")
        XCTAssertEqual(timer.label, "Disappearing messages")
        XCTAssertEqual(timer.value as? String, "4 weeks")

        for member in ["you", "ines-vidal"] {
            let badge = Self.element("group-member-admin-\(member)", in: app)
            XCTAssertTrue(badge.waitForExistence(timeout: UIWait.standard), "no Admin badge on \(member)")
            XCTAssertEqual(badge.label, "Admin")
        }
        XCTAssertEqual(Self.element("group-member-name-you", in: app).label, "You")
        XCTAssertEqual(Self.element("group-member-name-ines-vidal", in: app).label, "Ines Vidal")
        XCTAssertLessThan(
            Self.element("group-member-you", in: app).frame.minY,
            Self.element("group-member-ines-vidal", in: app).frame.minY,
            "You is not listed first"
        )

        let leave = app.buttons["group-leave"]
        if !leave.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(leave.waitForExistence(timeout: UIWait.standard), "no Leave group row")
        XCTAssertEqual(leave.label, "Leave group")
        XCTAssertGreaterThanOrEqual(leave.frame.height, 44)
    }

    @MainActor
    func testTheActionRowAndHeaderControls() {
        let app = Self.openGroupInfo()

        let expected = [
            ("group-action-call", "Call", false),
            ("group-action-mentions", "Mentions", true),
            ("group-action-search", "Search", true),
            ("group-action-poll", "Poll", false),
        ]
        for (identifier, label, enabled) in expected {
            let button = app.buttons[identifier]
            XCTAssertTrue(button.waitForExistence(timeout: UIWait.standard), identifier)
            XCTAssertEqual(button.label, label)
            XCTAssertEqual(button.isEnabled, enabled, "\(identifier) enabled state")
            XCTAssertGreaterThanOrEqual(button.frame.height, 44, identifier)
        }
        let back = app.buttons["group-back"]
        XCTAssertEqual(back.label, "Back to chats")
        XCTAssertGreaterThanOrEqual(back.frame.width, 44)
        XCTAssertTrue(app.buttons["group-edit"].exists, "an admin sees no Edit")

        back.tap()
        XCTAssertTrue(
            Self.element("conversation-title", in: app).waitForExistence(timeout: UIWait.standard),
            "Back did not return"
        )
    }

    @MainActor
    private static func openGroupInfo() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "group"]
        app.launch()
        let row = app.buttons["chat-row-tenants-union-group"]
        XCTAssertTrue(row.waitForExistence(timeout: 10), "the group's chat row never appeared")
        row.tap()
        let header = element("conversation-group-info", in: app)
        XCTAssertTrue(header.waitForExistence(timeout: 10), "the group conversation never opened")
        header.tap()
        XCTAssertTrue(element("group-name", in: app).waitForExistence(timeout: 10), "Group info never opened")
        return app
    }

    @MainActor
    private static func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }
}
