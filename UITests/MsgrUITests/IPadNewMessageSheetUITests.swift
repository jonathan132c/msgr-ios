import XCTest

/// MSGR-32.6-IOS, the iPad UI pass (`make uitest-ipad`, design/msgr/iPadNewMessage.dc.html): on an iPad simulator ⌘N
/// opens New message as a 540 × 660 pt form sheet over the split view — smaller than the window, centred, the chat
/// list column still behind it — titled "New message"; its cancel shortcut (⌘.) dismisses it; picking a contact
/// dismisses it and that chat is selected and open in the conversation COLUMN; a query nobody matches shows the empty
/// state verbatim.
///
/// Like IPadChatSelectionUITests it runs on an iPad destination only (skipped before launching anywhere else, since an
/// iPhone is compact by design and keeps the full-screen sheet); the device check lives in this test target, never in
/// app code. Every wait is a bounded predicate on the element's own state.
final class IPadNewMessageSheetUITests: XCTestCase {
    private static let noMatch =
        "No contacts match. Search by exact username to reach someone new; they'll get a message request."

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testCommandNOpensTheFormSheetOverTheSplitViewAndTheCancelShortcutDismissesIt() throws {
        let app = try Self.splitApp()
        let list = element(in: app, "split-chat-list-column")
        XCTAssertTrue(list.waitForExistence(timeout: UIWait.standard), "the split view has no chat list column")
        // ⌘N is the Chats columns' key command (MSGR-32.3-IOS's SplitChatsKeyboardShortcuts), enabled once the
        // column with its New message button has drawn.
        let newMessage = element(in: app, "chats-new-message")
        XCTAssertTrue(newMessage.waitForExistence(timeout: UIWait.standard), "the column has no New message button")
        let listFrame = list.frame

        // The simulator drops the first hardware key event a relaunched app receives (measured: ⌘N alone opened
        // nothing on every relaunch after the first, while a second key event always landed), so a no-op key — F1,
        // which nothing binds — takes that slot before the shortcut under test.
        app.typeKey(XCUIKeyboardKey.F1.rawValue, modifierFlags: [])
        app.typeKey("n", modifierFlags: .command)

        let sheet = element(in: app, "new-message-sheet")
        XCTAssertTrue(sheet.waitForExistence(timeout: UIWait.standard), "⌘N opened no New message sheet")
        wait(
            until: "the title reads New message", element(in: app, "new-message-title"),
            matches: "label == 'New message'"
        )

        // A form sheet, measured: 540 x 660, centred in the window and smaller than it, over the split view.
        let window = app.windows.firstMatch.frame
        let frame = sheet.frame
        XCTAssertEqual(frame.width, 540, accuracy: 1, "the sheet is not 540 pt wide: \(frame)")
        XCTAssertEqual(frame.height, 660, accuracy: 1, "the sheet is not 660 pt tall: \(frame)")
        XCTAssertLessThan(frame.width, window.width, "the sheet fills the window")
        XCTAssertTrue(window.insetBy(dx: -1, dy: -1).contains(frame), "the sheet leaves the window: \(frame)")
        XCTAssertEqual(frame.midX, window.midX, accuracy: 2, "the sheet is not horizontally centred")
        XCTAssertTrue(list.exists, "the chat list column went away behind the sheet")
        XCTAssertEqual(list.frame, listFrame, "the sheet moved the chat list column")

        // Cancel's `.cancelAction` shortcut is Escape and ⌘. on iPadOS. A synthesized Escape never reaches the app's
        // key commands on the iPadOS 26 simulator (even an explicit `.keyboardShortcut(.escape)` stays silent), so
        // the binding is driven here by ⌘.; Escape from a real hardware keyboard is docs/manual-tests.md's
        // MSGR-32.6-IOS check.
        app.typeKey(".", modifierFlags: .command)

        XCTAssertTrue(sheet.waitForNonExistence(timeout: UIWait.standard), "the cancel shortcut left the sheet open")
        XCTAssertTrue(list.exists, "the split view was lost when the sheet closed")
    }

    @MainActor
    func testCancelDismisses() throws {
        let app = try Self.openedSheet()
        let sheet = element(in: app, "new-message-sheet")
        let cancel = element(in: app, "new-message-cancel")
        XCTAssertTrue(cancel.waitForExistence(timeout: UIWait.standard), "the sheet has no Cancel")
        XCTAssertGreaterThanOrEqual(cancel.frame.height, 44)

        cancel.tap()

        XCTAssertTrue(sheet.waitForNonExistence(timeout: UIWait.standard), "Cancel left the sheet open")
    }

    @MainActor
    func testPickingAContactDismissesAndSelectsThatChatInTheConversationColumn() throws {
        let app = try Self.openedSheet()
        let sheet = element(in: app, "new-message-sheet")
        let mara = element(in: app, "new-message-contact-mara-okafor")
        XCTAssertTrue(mara.waitForExistence(timeout: UIWait.standard), "the sheet lists no Mara Okafor")
        XCTAssertGreaterThanOrEqual(mara.frame.height, 44)
        XCTAssertFalse(element(in: app, "split-conversation-column").exists, "a chat was open before one was picked")

        mara.tap()

        XCTAssertTrue(sheet.waitForNonExistence(timeout: UIWait.standard), "picking a contact left the sheet open")
        wait(
            until: "Mara's row reports the selected trait", element(in: app, "chat-row-mara-okafor"),
            matches: "isSelected == true"
        )
        let title = element(in: app, "conversation-title")
        let column = element(in: app, "split-conversation-column")
        let list = element(in: app, "split-chat-list-column")
        XCTAssertTrue(title.waitForExistence(timeout: UIWait.standard), "no conversation opened")
        wait(until: "the title reads Mara Okafor", title, matches: "label == 'Mara Okafor'")
        XCTAssertTrue(column.exists, "no conversation column")
        XCTAssertGreaterThanOrEqual(column.frame.minX, list.frame.maxX - 1, "the chat opened inside the list column")
        XCTAssertTrue(
            column.frame.insetBy(dx: -1, dy: -1).contains(title.frame),
            "the title is outside the conversation column: \(title.frame) in \(column.frame)"
        )
    }

    @MainActor
    func testNoMatchShowsTheEmptyStateVerbatim() throws {
        let app = try Self.openedSheet()
        let search = element(in: app, "new-message-search")
        XCTAssertTrue(search.waitForExistence(timeout: UIWait.standard), "the sheet has no search field")
        let section = element(in: app, "new-message-section")
        wait(until: "the section reads Contacts", section, matches: "label == 'Contacts'")

        search.tap()
        search.typeText("zz")

        let sentence = Self.noMatch.replacingOccurrences(of: "'", with: "\\'")
        wait(
            until: "the empty state is the verbatim sentence", element(in: app, "new-message-empty"),
            matches: "label == '\(sentence)'"
        )
        wait(until: "the section reads Results", section, matches: "label == 'Results'")
        XCTAssertFalse(element(in: app, "new-message-contact-mara-okafor").exists, "a contact survived the filter")
    }

    // MARK: - Helpers

    /// The signed-in launch with the artboard chats, on an iPad destination only, landscape.
    @MainActor
    private static func splitApp() throws -> XCUIApplication {
        try XCTSkipUnless(
            UIDevice.current.userInterfaceIdiom == .pad,
            "the New message form sheet is asserted on the iPad pass only"
        )
        let app = MsgrLaunch.app(arguments: ["-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "artboard"])
        XCUIDevice.shared.orientation = .landscapeLeft
        return app
    }

    /// The split launch with the New message sheet open (through its own button, so the keyboard path is only the first
    /// test's).
    @MainActor
    private static func openedSheet() throws -> XCUIApplication {
        let app = try splitApp()
        let button = app.descendants(matching: .any).matching(identifier: "chats-new-message").firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: UIWait.standard), "the column has no New message button")
        button.tap()
        let sheet = app.descendants(matching: .any).matching(identifier: "new-message-sheet").firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: UIWait.standard), "the New message button opened no sheet")
        return app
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
