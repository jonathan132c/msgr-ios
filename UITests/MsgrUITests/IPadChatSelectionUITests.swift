import XCTest

/// MSGR-32.12-IOS AC4, the iPad UI pass (`make uitest-ipad`): on an iPad simulator, tapping a chat row in the chat list
/// column shows that chat in the conversation COLUMN beside it (not pushed inside the 340 pt list column) and the row
/// reports the selected trait (design/msgr/iPadMain.dc.html's "Chats split view"). It also proves, through real taps,
/// that each chat keeps its own unsent draft across a switch and that Chat info opens the chat's info screen in the
/// conversation column.
///
/// The artboard chat list is seeded without choosing a chat, so before the first tap no row is selected and no
/// conversation is open. Like IPadShellUITests it runs on an iPad destination only (skipped before launching anywhere
/// else, since an iPhone is compact by design); the device check lives in this test target, never in app code. Every
/// wait is a bounded predicate on the element's own state.
final class IPadChatSelectionUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testTappingARowShowsThatChatInTheConversationColumnAndMarksTheRowSelected() throws {
        let app = try Self.splitApp()
        let dad = element(in: app, "chat-row-dad")
        let mara = element(in: app, "chat-row-mara-okafor")
        XCTAssertTrue(dad.waitForExistence(timeout: UIWait.standard), "the chat list has no Dad row")
        XCTAssertTrue(mara.waitForExistence(timeout: UIWait.standard), "the chat list has no Mara row")
        XCTAssertFalse(dad.isSelected, "a row was selected before any chat was chosen")
        XCTAssertFalse(element(in: app, "split-conversation-column").exists, "a chat was open before one was chosen")

        dad.tap()

        assertConversation("Dad", in: app)
        wait(until: "Dad's row reports the selected trait", dad, matches: "isSelected == true")
        XCTAssertFalse(mara.isSelected)

        mara.tap()

        assertConversation("Mara Okafor", in: app)
        wait(until: "Mara's row reports the selected trait", mara, matches: "isSelected == true")
        wait(until: "Dad's row no longer reports it", dad, matches: "isSelected == false")
    }

    /// Each chat keeps what was typed in it: A's text survives choosing B and coming back, and shows on A's row as
    /// "Draft: …" while B is open.
    @MainActor
    func testSwitchingChatsKeepsEachDraft() throws {
        let app = try Self.splitApp()
        let dad = element(in: app, "chat-row-dad")
        let mara = element(in: app, "chat-row-mara-okafor")
        XCTAssertTrue(dad.waitForExistence(timeout: UIWait.standard), "the chat list has no Dad row")

        dad.tap()
        let composer = composerField(in: app)
        composer.tap()
        composer.typeText("hello")
        wait(until: "the composer holds the text", composer, matches: "value == 'hello'")

        mara.tap()
        assertConversation("Mara Okafor", in: app)
        wait(until: "Dad's row previews the draft", dad, matches: "value == 'Draft: hello'")

        dad.tap()
        assertConversation("Dad", in: app)
        wait(until: "Dad's draft is back", composer, matches: "value == 'hello'")
    }

    /// MSGR-32.5-IOS replaced MSGR-32.12-IOS's push: in landscape Chat info opens the chat's info as the inspector
    /// beside the conversation (IPadInspectorUITests measures it on a group), not inside the chat list column, and its
    /// Close returns to the chat.
    @MainActor
    func testChatInfoOpensTheChatsInfoInTheConversationColumn() throws {
        let app = try Self.splitApp()
        let mara = element(in: app, "chat-row-mara-okafor")
        XCTAssertTrue(mara.waitForExistence(timeout: UIWait.standard), "the chat list has no Mara row")
        mara.tap()
        assertConversation("Mara Okafor", in: app)

        let info = element(in: app, "conversation-chat-info")
        XCTAssertTrue(info.waitForExistence(timeout: UIWait.standard), "the header has no Chat info button")
        XCTAssertGreaterThanOrEqual(info.frame.width, 44)
        info.tap()

        let list = element(in: app, "split-chat-list-column")
        let inspector = element(in: app, "conversation-inspector")
        XCTAssertTrue(inspector.waitForExistence(timeout: UIWait.standard), "Chat info opened no info")
        XCTAssertGreaterThanOrEqual(inspector.frame.minX, list.frame.maxX, "the info opened inside the list column")
        XCTAssertEqual(inspector.frame.width, 360, accuracy: 0.5)
        XCTAssertFalse(element(in: app, "contact-profile-back").exists, "the info was pushed, not drawn beside")
        XCTAssertTrue(mara.exists, "the chat list column went away")

        let close = element(in: app, "conversation-inspector-close")
        XCTAssertEqual(close.label, "Close contact info")
        close.tap()
        XCTAssertTrue(inspector.waitForNonExistence(timeout: UIWait.standard), "Close left the inspector open")
        XCTAssertTrue(element(in: app, "conversation-title").exists, "the conversation went away with the inspector")
    }

    // MARK: - Helpers

    /// The conversation column shows `name`'s chat: the header title reads it, and its frame lies inside the column,
    /// which starts where the chat list column ends — measured, never mere existence.
    @MainActor
    private func assertConversation(
        _ name: String,
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let title = element(in: app, "conversation-title")
        let column = element(in: app, "split-conversation-column")
        let list = element(in: app, "split-chat-list-column")
        XCTAssertTrue(
            title.waitForExistence(timeout: UIWait.standard), "no conversation for \(name)", file: file, line: line
        )
        wait(until: "the title reads \(name)", title, matches: "label == '\(name)'", file: file, line: line)
        XCTAssertTrue(column.exists, "no conversation column", file: file, line: line)
        XCTAssertGreaterThanOrEqual(
            column.frame.minX, list.frame.maxX - 1, "the conversation is not beside the list", file: file, line: line
        )
        XCTAssertTrue(
            column.frame.insetBy(dx: -1, dy: -1).contains(title.frame),
            "the title is outside the conversation column: \(title.frame) in \(column.frame)",
            file: file, line: line
        )
    }

    /// The signed-in launch with the artboard chats, on an iPad destination only.
    @MainActor
    private static func splitApp() throws -> XCUIApplication {
        try XCTSkipUnless(
            UIDevice.current.userInterfaceIdiom == .pad,
            "the chats split view is asserted on the iPad pass only"
        )
        let app = MsgrLaunch.app(arguments: ["-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "artboard"])
        // The artboard is a 1180 pt landscape window: with the sidebar and the 340 pt list open, a portrait iPad Pro
        // 11-inch (834 pt) leaves the conversation column only 246 pt. Landscape gives it about 600 pt, where the
        // header's three 44 pt buttons and the name fit.
        XCUIDevice.shared.orientation = .landscapeLeft
        return app
    }

    @MainActor
    private func composerField(in app: XCUIApplication) -> XCUIElement {
        let field = element(in: app, "conversation-composer")
        XCTAssertTrue(field.waitForExistence(timeout: UIWait.standard), "the conversation shows no composer")
        return field
    }

    @MainActor
    private func element(in app: XCUIApplication, _ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    @MainActor
    private func wait(
        until description: String,
        _ element: XCUIElement,
        matches format: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: format), object: element)
        XCTAssertEqual(
            XCTWaiter.wait(for: [expectation], timeout: UIWait.standard), .completed, description,
            file: file, line: line
        )
    }
}
