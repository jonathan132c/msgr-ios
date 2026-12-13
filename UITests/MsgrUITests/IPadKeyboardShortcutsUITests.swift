import XCTest

/// MSGR-32.3-IOS, the iPad UI pass (`make uitest-ipad`): the Chats split view's hardware keyboard
/// (design/msgr/iPadMain.dc.html, the "Chats split view" artboard). ⌘[ and ⌘] arrive as hardware key events
/// (`typeKey`) with the composer focused and choose the previous / next chat with the conversation column following.
/// The test also measures the "Return to send" hint (present only while a hardware keyboard is attached, which the
/// launch forces with `-msgr-ui-test-hardware-keyboard attached|detached`: the simulator's own keyboard state is not
/// reliable) and the ⌘F chip in the search field.
///
/// What XCUITest cannot deliver on the iOS 17.5 simulator, nor on the iPad Pro 11-inch (M4) iOS 26.0 one
/// `make uitest-ipad` uses (Xcode 27.2): `typeKey` reaches the app only for bracket shortcuts; a letter shortcut
/// (⌘N, ⌘F) and Return / Shift-Return are not delivered to the app at all (measured: Return did not even insert a
/// newline in a plain, detached field; on iOS 26.0 `typeKey(.return, modifierFlags: .shift)` between two `typeText`
/// calls left "firstsecond", and ⌘N / ⌘F — app- or element-level, composer focused or not — opened and focused
/// nothing), and `typeText("\n")` is a text-input event that bypasses key handling. Those four commands are
/// therefore proven where they can be: the hosted
/// `SplitChatsKeyboardTests` run the exact closures the shortcut buttons hold, `SplitChatsKeyCommandsTests` reads
/// the key commands UIKit registered (⌘N, ⌘F, ⌘[, ⌘] with the overlay's titles), `ComposerReturnKeyTests` pins the
/// Return truth table, and docs/manual-tests.md has the real-keyboard pass.
///
/// Like the other iPad passes it runs on an iPad destination only (skipped before launching anywhere else; the
/// device check lives in this test target, never in app code), and every wait is a bounded predicate on the
/// element's own state.
final class IPadKeyboardShortcutsUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    // MARK: - ⌘[ / ⌘]

    @MainActor
    func testCommandBracketsSelectThePreviousAndNextChat() throws {
        let app = try Self.splitApp(keyboard: "attached")
        openChat("dad", in: app)
        _ = focusedComposer(in: app)
        let dad = element(in: app, "chat-row-dad")

        app.typeKey("]", modifierFlags: .command)
        assertConversation("Family", in: app)
        wait(until: "Family's row is selected", element(in: app, "chat-row-family"), matches: "isSelected == true")
        wait(until: "Dad's row is not", dad, matches: "isSelected == false")

        app.typeKey("[", modifierFlags: .command)
        assertConversation("Dad", in: app)
        wait(until: "Dad's row is selected", dad, matches: "isSelected == true")

        app.typeKey("[", modifierFlags: .command)
        assertConversation("Tenants Union", in: app)
        wait(
            until: "Tenants Union's row is selected", element(in: app, "chat-row-tenants-union"),
            matches: "isSelected == true"
        )
    }

    // MARK: - Hints

    @MainActor
    func testReturnToSendHintShowsOnlyWithAHardwareKeyboard() throws {
        let app = try Self.splitApp(keyboard: "attached")
        openChat("dad", in: app)
        let composer = composerField(in: app)
        let hint = element(in: app, "conversation-return-hint")
        XCTAssertTrue(hint.waitForExistence(timeout: UIWait.standard), "no Return to send hint with a keyboard")
        XCTAssertEqual(hint.label, "Return to send")
        let column = element(in: app, "split-conversation-column")
        XCTAssertGreaterThanOrEqual(hint.frame.minX, composer.frame.maxX - 1, "the hint is not after the text")
        XCTAssertTrue(
            (composer.frame.minY ... composer.frame.maxY).contains(hint.frame.midY),
            "the hint is not on the field's line"
        )
        XCTAssertTrue(column.frame.insetBy(dx: -1, dy: -1).contains(hint.frame), "the hint is outside the column")
        let attachedWidth = composer.frame.width

        app.terminate()
        app.launchArguments = Self.arguments(keyboard: "detached")
        MsgrLaunch.relaunch(app)
        openChat("dad", in: app)
        let detachedComposer = composerField(in: app)
        XCTAssertFalse(element(in: app, "conversation-return-hint").exists, "the hint showed with no keyboard")
        XCTAssertGreaterThan(
            detachedComposer.frame.width, attachedWidth, "the field did not take the hint's room back"
        )
    }

    @MainActor
    func testTheSearchFieldShowsTheCommandFHintAndNewMessageIsLabelled() throws {
        let app = try Self.splitApp(keyboard: "attached")
        let hint = element(in: app, "chats-search-hint")
        let search = element(in: app, "chats-search")
        let list = element(in: app, "split-chat-list-column")
        XCTAssertTrue(hint.waitForExistence(timeout: UIWait.standard), "the search field shows no ⌘F hint")
        XCTAssertTrue(search.waitForExistence(timeout: UIWait.standard))
        XCTAssertEqual(hint.label, "⌘F")
        XCTAssertGreaterThanOrEqual(hint.frame.minX, search.frame.maxX - 1, "the hint is not after the field's text")
        XCTAssertTrue(list.frame.insetBy(dx: -1, dy: -1).contains(hint.frame), "the hint is outside the list column")
        let newMessage = element(in: app, "chats-new-message")
        XCTAssertTrue(newMessage.waitForExistence(timeout: UIWait.standard), "no New message button")
        XCTAssertEqual(newMessage.label, "New message", "the spoken label carries no shortcut")
    }

    // MARK: - Helpers

    private static func arguments(keyboard: String) -> [String] {
        [
            "-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "artboard",
            "-msgr-ui-test-hardware-keyboard", keyboard,
        ]
    }

    /// The signed-in launch with the artboard chats and the forced keyboard state, on an iPad destination only.
    @MainActor
    private static func splitApp(keyboard: String) throws -> XCUIApplication {
        try XCTSkipUnless(
            UIDevice.current.userInterfaceIdiom == .pad,
            "the chats split view is asserted on the iPad pass only"
        )
        let app = MsgrLaunch.app(arguments: arguments(keyboard: keyboard))
        // Landscape, as IPadChatSelectionUITests: portrait leaves the conversation column too narrow.
        XCUIDevice.shared.orientation = .landscapeLeft
        return app
    }

    @MainActor
    private func openChat(_ id: String, in app: XCUIApplication) {
        let row = element(in: app, "chat-row-\(id)")
        XCTAssertTrue(row.waitForExistence(timeout: UIWait.standard), "the chat list has no \(id) row")
        row.tap()
        XCTAssertTrue(
            element(in: app, "conversation-title").waitForExistence(timeout: UIWait.standard), "\(id) did not open"
        )
    }

    /// The composer, tapped so it holds the keyboard focus.
    @MainActor
    private func focusedComposer(in app: XCUIApplication) -> XCUIElement {
        let field = composerField(in: app)
        field.tap()
        wait(until: "the composer has keyboard focus", field, matches: "hasKeyboardFocus == true")
        return field
    }

    @MainActor
    private func composerField(in app: XCUIApplication) -> XCUIElement {
        let field = element(in: app, "conversation-composer")
        XCTAssertTrue(field.waitForExistence(timeout: UIWait.standard), "the conversation shows no composer")
        return field
    }

    /// The conversation column shows `name`'s chat: the header title reads it, and its frame lies inside the column,
    /// which starts where the chat list column ends.
    @MainActor
    private func assertConversation(_ name: String, in app: XCUIApplication) {
        let title = element(in: app, "conversation-title")
        let column = element(in: app, "split-conversation-column")
        let list = element(in: app, "split-chat-list-column")
        XCTAssertTrue(title.waitForExistence(timeout: UIWait.standard), "no conversation for \(name)")
        wait(until: "the title reads \(name)", title, matches: "label == '\(name)'")
        XCTAssertGreaterThanOrEqual(column.frame.minX, list.frame.maxX - 1, "the conversation is not beside the list")
        XCTAssertTrue(
            column.frame.insetBy(dx: -1, dy: -1).contains(title.frame),
            "the title is outside the conversation column: \(title.frame) in \(column.frame)"
        )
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
