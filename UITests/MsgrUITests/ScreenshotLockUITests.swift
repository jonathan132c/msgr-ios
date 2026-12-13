import XCTest

/// MSGR-33.10-IOS AC4 / AC5 on the DEBUG-only seeded launch: an in-memory keychain holding a registration, the
/// Conversation artboard's chat with Mara (`-msgr-ui-test-chats conversation`) or the Group artboard
/// (`-msgr-ui-test-chats group`) and `-msgr-ui-test-screenshot-lock direct|group`, which stores Block screenshots OFF
/// and the other side's requirement through the production writers. The messages stay stored; the lock only hides them.
/// Nothing here reaches a server. Every wait is on the element's own state, bounded.
final class ScreenshotLockUITests: XCTestCase {
    private static let maraBodies = [
        "Did the draft agreement come through?",
        "Yes, reading it now. Sending notes tonight.",
        "Call me when you're free",
    ]
    private static let groupBodies = ["Meeting moved to Thursday at 7"]
    private static let lockedLine = "Locked: screenshots allowed"
    private static let title = "Screenshots are allowed on this device"
    private static let turnOn = "Turn on Block screenshots"

    override func setUp() {
        continueAfterFailure = false
    }

    /// AC4 + AC5: the chat list row reads exactly the locked line (and none of the seeded text), and opening the chat
    /// shows the card and its button with no message text and no composer anywhere in the hierarchy.
    @MainActor
    func testLockedChatShowsCardAndNoMessageText() {
        let app = Self.launch(lock: "direct", chats: "conversation")
        let row = app.buttons["chat-row-mara-okafor"]
        XCTAssertTrue(row.waitForExistence(timeout: UIWait.standard), "Mara's chat row never appeared")

        XCTAssertEqual(row.value as? String, Self.lockedLine, "the row did not read the locked line")
        XCTAssertTrue(row.label.contains("Mara Okafor"), "the row lost the name: \(row.label)")
        for body in Self.maraBodies {
            XCTAssertFalse(row.label.contains(body), "the row label leaked: \(body)")
            XCTAssertFalse(app.staticTexts[body].exists, "the chat list leaked: \(body)")
        }

        row.tap()
        let card = Self.element("conversation-screenshot-lock", in: app)
        XCTAssertTrue(card.waitForExistence(timeout: UIWait.standard), "the lock card never appeared")
        XCTAssertTrue(app.staticTexts[Self.title].exists, "no card title")
        XCTAssertTrue(
            app.staticTexts["Mara Okafor only shares this chat with devices that block screenshots."].exists,
            "no card line naming the peer"
        )
        let button = app.buttons["conversation-screenshot-lock-button"]
        XCTAssertTrue(button.exists, "no Turn on Block screenshots button")
        XCTAssertEqual(button.label, Self.turnOn)
        // The frame is in screen points after the card's centring, so an exact 44 pt reads 43.99999999999994.
        XCTAssertGreaterThanOrEqual(button.frame.height, 44 - 0.001, "the button is under 44 pt")
        XCTAssertTrue(Self.element("conversation-title", in: app).exists, "the header is gone")
        Self.assertNoMessages(in: app, bodies: Self.maraBodies)
    }

    /// AC4, second half: tapping the button turns Block screenshots on and the messages and composer appear at once.
    @MainActor
    func testTurnOnBlockScreenshotsUnlocks() {
        let app = Self.launch(lock: "direct", chats: "conversation")
        let row = app.buttons["chat-row-mara-okafor"]
        XCTAssertTrue(row.waitForExistence(timeout: UIWait.standard))
        row.tap()
        let button = app.buttons["conversation-screenshot-lock-button"]
        XCTAssertTrue(button.waitForExistence(timeout: UIWait.standard), "the lock card never appeared")

        button.tap()

        let card = Self.element("conversation-screenshot-lock", in: app)
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: card)
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: UIWait.standard), .completed, "the card stayed")
        let body = Self.element("message-body-mara-okafor-1402", in: app)
        XCTAssertTrue(body.waitForExistence(timeout: UIWait.standard), "the messages did not appear")
        XCTAssertEqual(body.label, "Yes, reading it now. Sending notes tonight.")
        let composer = app.textViews["conversation-composer"].exists
            ? app.textViews["conversation-composer"]
            : app.textFields["conversation-composer"]
        XCTAssertTrue(composer.waitForExistence(timeout: UIWait.standard), "the composer did not appear")
    }

    /// AC4 for a group: the card carries the admins' line and no message text.
    @MainActor
    func testGroupLockCopy() {
        let app = Self.launch(lock: "group", chats: "group")
        let row = app.buttons["chat-row-tenants-union-group"]
        XCTAssertTrue(row.waitForExistence(timeout: UIWait.standard), "the group's chat row never appeared")
        XCTAssertEqual(row.value as? String, Self.lockedLine)
        for body in Self.groupBodies {
            XCTAssertFalse(row.label.contains(body), "the row label leaked: \(body)")
        }

        row.tap()

        XCTAssertTrue(
            Self.element("conversation-screenshot-lock", in: app).waitForExistence(timeout: UIWait.standard),
            "the lock card never appeared"
        )
        XCTAssertTrue(app.staticTexts[Self.title].exists)
        XCTAssertTrue(
            app.staticTexts["This group's admins only share it with devices that block screenshots."].exists,
            "no card line for the group"
        )
        XCTAssertTrue(app.buttons["conversation-screenshot-lock-button"].exists)
        Self.assertNoMessages(in: app, bodies: Self.groupBodies)
    }

    // MARK: - Helpers

    @MainActor
    private static func launch(lock: String, chats: String) -> XCUIApplication {
        MsgrLaunch.app(arguments: [
            "-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", chats,
            "-msgr-ui-test-screenshot-lock", lock,
        ])
    }

    /// No seeded body in any static text or text view, and no composer.
    @MainActor
    private static func assertNoMessages(in app: XCUIApplication, bodies: [String]) {
        for body in bodies {
            XCTAssertFalse(app.staticTexts[body].exists, "a locked chat drew: \(body)")
            XCTAssertFalse(app.textViews[body].exists, "a locked chat drew a text view: \(body)")
            let contains = NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", body, body)
            XCTAssertFalse(
                app.descendants(matching: .any).matching(contains).firstMatch.exists,
                "a locked chat's hierarchy holds: \(body)"
            )
        }
        XCTAssertFalse(app.textViews["conversation-composer"].exists, "a locked chat drew its composer")
        XCTAssertFalse(app.textFields["conversation-composer"].exists, "a locked chat drew its composer")
        XCTAssertFalse(element("conversation-messages", in: app).exists, "a locked chat drew its message list")
    }

    @MainActor
    private static func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }
}
