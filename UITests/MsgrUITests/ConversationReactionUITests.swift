import XCTest

/// MSGR-5.18-IOS: one emoji selection closes the reaction presentation without another dismissal gesture.
/// The seeded launches use no-op messaging: these tests cover dismissal, not reaction persistence or delivery.
final class ConversationReactionUITests: XCTestCase {
    private static let messageID = "mara-okafor-1402"
    private static let quickReactions = ["❤️", "👍", "👎", "😂", "😮", "😢"]

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testQuickReactionSelectionClosesContextMenu() {
        for emoji in Self.quickReactions {
            XCTContext.runActivity(named: "Quick reaction \(emoji)") { _ in
                let app = openConversation()
                defer { app.terminate() }
                openContextMenu(in: app)

                waitForElement("message-react-\(emoji)", in: app, hittable: true).tap()

                assertReactionPresentationClosed(in: app, emoji: emoji, context: "quick reaction \(emoji)")
            }
        }
    }

    @MainActor
    func testSelectingOwnQuickReactionClosesContextMenu() {
        let app = openConversation(fixture: "conversation-pinned")
        defer { app.terminate() }
        assertOwnReaction(in: app)
        openContextMenu(in: app)

        waitForElement("message-react-👍", in: app, hittable: true).tap()

        assertReactionPresentationClosed(in: app, emoji: "👍", context: "own quick reaction")
    }

    @MainActor
    func testExtendedReactionSelectionClosesPickerAndContextMenu() {
        let app = openConversation()
        defer { app.terminate() }

        selectExtendedReaction("🎉", in: app)

        assertReactionPresentationClosed(in: app, emoji: "🎉", context: "extended reaction")
    }

    @MainActor
    func testSelectingOwnReactionFromExtendedPickerClosesPickerAndContextMenu() {
        let app = openConversation(fixture: "conversation-pinned")
        defer { app.terminate() }
        assertOwnReaction(in: app)

        selectExtendedReaction("👍", in: app)

        assertReactionPresentationClosed(in: app, emoji: "👍", context: "own extended reaction")
    }

    @MainActor
    private func openConversation(fixture: String = "conversation") -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", fixture]
        app.launch()
        waitForElement("chat-row-mara-okafor", in: app, hittable: true).tap()
        waitForElement("conversation-title", in: app)
        waitForElement("message-body-\(Self.messageID)", in: app, hittable: true)
        return app
    }

    @MainActor
    private func openContextMenu(in app: XCUIApplication) {
        let body = waitForElement("message-body-\(Self.messageID)", in: app, hittable: true)
        body.press(forDuration: 1)
        waitForElement("message-menu-more", in: app, hittable: true)
        for emoji in Self.quickReactions {
            waitForElement("message-react-\(emoji)", in: app, hittable: true)
        }
    }

    @MainActor
    private func assertOwnReaction(in app: XCUIApplication) {
        let pill = waitForElement("message-reaction-\(Self.messageID)-👍", in: app)
        let ownReaction = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", "👍, 1 reaction, including yours"),
            object: pill
        )
        assertCompleted([ownReaction], in: app, context: "the target message has this account's 👍 reaction")
    }

    @MainActor
    private func selectExtendedReaction(_ emoji: String, in app: XCUIApplication) {
        openContextMenu(in: app)
        waitForElement("message-menu-more", in: app, hittable: true).tap()
        waitForElement("reaction-picker", in: app)
        waitForElement("reaction-picker-\(emoji)", in: app, hittable: true).tap()
    }

    @MainActor
    private func assertReactionPresentationClosed(in app: XCUIApplication, emoji: String, context: String) {
        let identifiers = Self.quickReactions.map { "message-react-\($0)" } + [
            "message-menu-more", "message-menu-reply", "reaction-picker", "reaction-picker-\(emoji)",
        ]
        let gone = identifiers.map { identifier in
            XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "exists == false"),
                object: Self.element(identifier, in: app)
            )
        }
        // Observe the selection's own dismissal transition; do not tap outside, press Back or swipe the sheet away.
        assertCompleted(gone, in: app, context: "\(context) closes the reaction presentation")
        attachScreenshot("\(context)-dismissed", in: app)
    }

    @discardableResult
    @MainActor
    private func waitForElement(_ identifier: String, in app: XCUIApplication, hittable: Bool = false) -> XCUIElement {
        let element = Self.element(identifier, in: app)
        let present = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: hittable ? "exists == true AND hittable == true" : "exists == true"),
            object: element
        )
        assertCompleted([present], in: app, context: "\(identifier) is \(hittable ? "hittable" : "present")")
        return element
    }

    @MainActor
    private func assertCompleted(_ expectations: [XCTestExpectation], in app: XCUIApplication, context: String) {
        let result = XCTWaiter.wait(for: expectations, timeout: UIWait.standard)
        if result != .completed {
            let tree = XCTAttachment(string: app.debugDescription)
            tree.name = "\(context)-accessibility-tree"
            tree.lifetime = .keepAlways
            add(tree)
            attachScreenshot("\(context)-failure", in: app)
        }
        XCTAssertEqual(result, .completed, context)
    }

    @MainActor
    private func attachScreenshot(_ name: String, in app: XCUIApplication) {
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "reaction-\(name)"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    @MainActor
    private static func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }
}
