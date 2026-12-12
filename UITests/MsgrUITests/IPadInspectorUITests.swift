import XCTest

/// MSGR-32.5-IOS AC1, the iPad UI pass (`make uitest-ipad`): on an iPad simulator in landscape, Chat info on a group
/// shows a 360 pt inspector beside the visible conversation (design/msgr/iPadGroupInfo.dc.html), and it hides again by
/// Chat info or by "Close group info". Every clause MEASURES frames — the inspector's width and trailing edge, the chat
/// list narrowing from 340 to 320 pt, the sidebar going and returning, the conversation's composer keeping its room —
/// never mere presence. A push instead of an inspector fails the first clause: the pushed screen has `group-back`.
///
/// Like IPadChatSelectionUITests it runs on an iPad destination only (skipped before launching anywhere else, since an
/// iPhone is compact by design). Every wait is a bounded predicate on the element's own state.
final class IPadInspectorUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    /// Clauses 1a and 1b: the inspector appears at 360 pt at the window's trailing edge, the list narrows to 320 pt,
    /// the sidebar is gone, and the conversation stays visible and usable beside it.
    @MainActor
    func testChatInfoOpensA360ptInspectorBesideTheConversation() throws {
        let app = try Self.groupApp()
        let list = element(in: app, "split-chat-list-column")
        let before = list.frame.width
        XCTAssertEqual(before, 340, accuracy: 1, "the chat list is not the artboard's 340 pt before Chat info")
        XCTAssertTrue(element(in: app, "sidebar").exists, "the sidebar is not drawn before Chat info")

        try Self.openChatInfo(in: app)

        let inspector = element(in: app, "conversation-inspector")
        XCTAssertEqual(inspector.frame.width, 360, accuracy: 0.5, "the inspector is not 360 pt wide")
        XCTAssertEqual(inspector.frame.maxX, app.windows.firstMatch.frame.maxX, accuracy: 1, "not at the trailing edge")
        wait(until: "the chat list narrowed to 320 pt", list) { $0.frame.width.rounded() == 320 }
        waitForNonExistence(element(in: app, "sidebar"), "the sidebar stays beside the inspector")
        XCTAssertFalse(element(in: app, "group-back").exists, "Chat info pushed a screen instead of an inspector")

        // The conversation is still shown beside it: header title, composer — measured against the two neighbours.
        let title = element(in: app, "conversation-title")
        let composer = element(in: app, "conversation-composer-bar")
        XCTAssertTrue(title.exists && title.isHittable, "the conversation header is not usable")
        XCTAssertEqual(title.label, "Tenants Union")
        XCTAssertTrue(composer.exists, "the conversation has no composer")
        XCTAssertLessThanOrEqual(composer.frame.maxX, inspector.frame.minX + 0.5, "the composer runs under it")
        XCTAssertGreaterThanOrEqual(composer.frame.minX, list.frame.maxX - 1, "the composer runs under the chat list")
        XCTAssertGreaterThanOrEqual(composer.frame.width, 224, "the conversation has no room left")
        XCTAssertTrue(element(in: app, "conversation-composer").isHittable, "the composer cannot be tapped")
    }

    /// Clause 1c: Chat info again ("Hide chat info", selected while the inspector shows) hides it and the layout
    /// comes back — the list at 340 pt, the sidebar, the composer grown into the freed room.
    @MainActor
    func testChatInfoAgainHidesTheInspector() throws {
        let app = try Self.groupApp()
        try Self.openChatInfo(in: app)
        let inspector = element(in: app, "conversation-inspector")
        let inspectorLeft = inspector.frame.minX
        let info = element(in: app, "conversation-chat-info")
        XCTAssertEqual(info.label, "Hide chat info")
        XCTAssertTrue(info.isSelected, "Chat info is not selected while the inspector shows")

        info.tap()

        waitForNonExistence(inspector, "the inspector stayed after Chat info was tapped again")
        wait(until: "the chat list is back at 340 pt", element(in: app, "split-chat-list-column")) {
            $0.frame.width.rounded() == 340
        }
        XCTAssertTrue(element(in: app, "sidebar").waitForExistence(timeout: UIWait.standard), "the sidebar is gone")
        wait(until: "the composer grew past where the inspector was", element(in: app, "conversation-composer-bar")) {
            $0.frame.maxX > inspectorLeft
        }
        XCTAssertEqual(element(in: app, "conversation-chat-info").label, "Chat info")
    }

    /// Clause 1d: the inspector's own "Close group info" hides it the same way.
    @MainActor
    func testCloseGroupInfoHidesTheInspector() throws {
        let app = try Self.groupApp()
        try Self.openChatInfo(in: app)
        let close = element(in: app, "conversation-inspector-close")
        XCTAssertEqual(close.label, "Close group info")
        XCTAssertGreaterThanOrEqual(close.frame.width, 44)
        XCTAssertGreaterThanOrEqual(close.frame.height, 44)

        close.tap()

        waitForNonExistence(element(in: app, "conversation-inspector"), "Close group info left the inspector open")
        wait(until: "the chat list is back at 340 pt", element(in: app, "split-chat-list-column")) {
            $0.frame.width.rounded() == 340
        }
        XCTAssertTrue(element(in: app, "sidebar").waitForExistence(timeout: UIWait.standard), "the sidebar is gone")
    }

    /// AC2 on the device (the proof of record is GroupInfoMuteTests): Mute in the inspector stores the group as muted
    /// and the tile reads "Muted".
    @MainActor
    func testMuteInTheInspectorReadsMuted() throws {
        let app = try Self.groupApp()
        try Self.openChatInfo(in: app)
        let mute = element(in: app, "group-inspector-action-mute")
        XCTAssertTrue(mute.waitForExistence(timeout: UIWait.standard), "the inspector has no Mute tile")
        XCTAssertEqual(mute.label, "Mute")

        mute.tap()

        wait(until: "the tile reads Muted", mute) { $0.label == "Muted" }
        XCTAssertTrue(mute.isSelected)
    }

    // MARK: - Helpers

    /// The signed-in launch with the group artboard, in landscape, on an iPad destination only, with the group's chat
    /// open in the conversation column.
    @MainActor
    private static func groupApp() throws -> XCUIApplication {
        try XCTSkipUnless(
            UIDevice.current.userInterfaceIdiom == .pad,
            "the info inspector is asserted on the iPad pass only"
        )
        // The artboard is a 1180 pt landscape window; a portrait iPad Pro 11-inch (834 pt) cannot hold 320 + 360 + a
        // usable conversation, so Chat info stays the pushed screen there (SidebarStyle.inspectorFits).
        XCUIDevice.shared.orientation = .landscapeLeft
        // `-msgr-ui-test-store-mute`: Mute writes the stored flag through the storage-backed messaging.
        let app = MsgrLaunch.app(arguments: [
            "-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "group", "-msgr-ui-test-store-mute",
        ])
        let row = element(in: app, "chat-row-tenants-union-group")
        XCTAssertTrue(row.waitForExistence(timeout: UIWait.standard), "the chat list has no Tenants Union row")
        row.tap()
        let title = element(in: app, "conversation-title")
        XCTAssertTrue(title.waitForExistence(timeout: UIWait.standard), "no conversation for Tenants Union")
        return app
    }

    /// Taps Chat info and waits for the inspector.
    @MainActor
    private static func openChatInfo(in app: XCUIApplication) throws {
        let info = element(in: app, "conversation-chat-info")
        XCTAssertTrue(info.waitForExistence(timeout: UIWait.standard), "the header has no Chat info button")
        XCTAssertEqual(info.label, "Chat info")
        info.tap()
        let inspector = element(in: app, "conversation-inspector")
        XCTAssertTrue(inspector.waitForExistence(timeout: UIWait.standard), "Chat info opened no inspector")
    }

    @MainActor
    private static func element(in app: XCUIApplication, _ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    @MainActor
    private func element(in app: XCUIApplication, _ identifier: String) -> XCUIElement {
        Self.element(in: app, identifier)
    }

    /// Waits until `condition` holds for `element`, bounded.
    @MainActor
    private func wait(
        until description: String,
        _ element: XCUIElement,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ condition: @escaping (XCUIElement) -> Bool
    ) {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in condition(element) }, object: nil
        )
        XCTAssertEqual(
            XCTWaiter.wait(for: [expectation], timeout: UIWait.standard), .completed, description,
            file: file, line: line
        )
    }

    @MainActor
    private func waitForNonExistence(
        _ element: XCUIElement, _ description: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertTrue(element.waitForNonExistence(timeout: UIWait.standard), description, file: file, line: line)
    }
}
