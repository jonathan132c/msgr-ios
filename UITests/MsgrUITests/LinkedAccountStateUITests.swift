import XCTest

/// MSGR-32.4-IOS AC1 / AC3, the UI pass on BOTH idioms (the linked state comes from the stub's device id 2, not the
/// idiom): a linked iPad's account-state channel goes live only once initial sync has completed, and a sent-message
/// change the phone synced then appears in the iPad conversation as sent BY ME and updates in place.
///
/// The in-process "phone" (`-msgr-ui-test-account-state vector`, DEBUG) is the published vector applied through the
/// production decoder / routing / `MessageStore.apply`, and the channel is the PRODUCTION `AccountStateChannel` and
/// `AccountStatePublisher` with the real completion marker and progress feed, whose sender only records the KIND of
/// each
/// document it would have sent. While `hold` withholds the last chunk the probe reads `started=0 applied=0`; after the
/// release probe is tapped the overlay is gone and it reads `started=1`. Every wait is on the probe's own predicate.
final class LinkedAccountStateUITests: XCTestCase {
    private static let probe = "ui-test-account-state"

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    private func launch() -> XCUIApplication {
        MsgrLaunch.app(arguments: [
            "-msgr-ui-test-keychain", "registered",
            "-msgr-ui-test-chats", "empty",
            "-msgr-ui-test-initial-sync", "hold",
            "-msgr-ui-test-account-state", "vector",
        ])
    }

    @MainActor
    private func element(in app: XCUIApplication, _ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    /// The probe's value is `started=<0|1> applied=<n> sent=<kinds> conversation=<id|none>`.
    @MainActor
    private func awaitProbe(_ app: XCUIApplication, _ format: String, _ description: String) {
        let probe = element(in: app, Self.probe)
        XCTAssertTrue(probe.waitForExistence(timeout: UIWait.standard), "the account-state probe never appeared")
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: format), object: probe)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: UIWait.standard), .completed, description)
    }

    @MainActor
    private func conversationID(_ app: XCUIApplication) throws -> String {
        let value = try XCTUnwrap(element(in: app, Self.probe).value as? String)
        let id = try XCTUnwrap(value.components(separatedBy: "conversation=").last)
        XCTAssertNotEqual(id, "none")
        return id
    }

    @MainActor
    private func body(in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'message-body-'"))
            .firstMatch
    }

    @MainActor
    func testTheChannelStartsOnlyAfterInitialSyncAndThePhonesMessageIsSentByMeAndEditsInPlace() throws {
        let app = launch()

        // Before completion: the overlay is up and the channel has not started; nothing was applied.
        let overlay = element(in: app, "initial-sync-overlay")
        XCTAssertTrue(overlay.waitForExistence(timeout: UIWait.standard), "the sync overlay never appeared")
        awaitProbe(app, "value == 'started=0 applied=0 sent= conversation=none'", "the channel started early")

        // The completion marker, not the request, starts it.
        let release = element(in: app, "ui-test-initial-sync-release")
        XCTAssertTrue(release.waitForExistence(timeout: UIWait.standard), "the release probe is missing")
        release.tap()
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: overlay)
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: UIWait.standard), .completed, "the overlay stayed")
        awaitProbe(app, "value BEGINSWITH 'started=1 applied=1'", "the phone's sent message was not applied")

        // The phone's sent message is listed and opens with its bubble on the SENT side, measured.
        let id = try conversationID(app)
        let row = element(in: app, "chat-row-\(id)")
        XCTAssertTrue(row.waitForExistence(timeout: UIWait.standard), "the synced chat is not listed")
        row.tap()
        let text = body(in: app)
        XCTAssertTrue(text.waitForExistence(timeout: UIWait.standard), "the conversation shows no message")
        XCTAssertEqual(text.label, "hi")
        let list = element(in: app, "conversation-messages")
        XCTAssertTrue(list.waitForExistence(timeout: UIWait.standard))
        // The side is the BUBBLE's frame: the body text sits inside its padding beside the wider status caption. That
        // frame is the bubble's max-width frame, which in the iPad's narrow portrait column takes exactly half the row
        // beside the sent row's leading spacer (its minX IS the list's midX), so the side is read from its centre.
        let messageID = String(text.identifier.dropFirst("message-body-".count))
        let bubble = element(in: app, "message-bubble-\(messageID)")
        XCTAssertTrue(bubble.waitForExistence(timeout: UIWait.standard), "the message has no bubble")
        let frame = bubble.frame
        XCTAssertGreaterThan(frame.midX, list.frame.midX, "the phone's message is drawn on the received side")
        XCTAssertGreaterThan(frame.maxX, list.frame.maxX - 48, "the sent bubble is not at the trailing padding")
        XCTAssertLessThanOrEqual(frame.maxX, list.frame.maxX + 1)

        // The phone's edit changes the SAME open bubble: no reopen.
        let edit = element(in: app, "ui-test-account-state-edit")
        XCTAssertTrue(edit.waitForExistence(timeout: UIWait.standard), "the edit probe is missing")
        edit.tap()
        let fixed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == 'fixed'"), object: text)
        XCTAssertEqual(
            XCTWaiter.wait(for: [fixed], timeout: UIWait.standard),
            .completed,
            "the open bubble never changed"
        )
        awaitProbe(app, "value BEGINSWITH 'started=1 applied=2'", "the edit was not applied")
    }

    @MainActor
    func testAFolderMadeOnTheIPadIsPublishedThroughTheStartedChannel() throws {
        try XCTSkipUnless(
            UIDevice.current.userInterfaceIdiom == .pad,
            "the sidebar's New folder row is the regular layout's entry; compact is covered by the XCTest wiring"
        )
        let app = launch()
        let release = element(in: app, "ui-test-initial-sync-release")
        XCTAssertTrue(release.waitForExistence(timeout: UIWait.standard), "the release probe is missing")
        release.tap()
        awaitProbe(app, "value BEGINSWITH 'started=1'", "the channel never started")

        let newFolder = element(in: app, "sidebar-new-folder")
        XCTAssertTrue(newFolder.waitForExistence(timeout: UIWait.standard), "the sidebar has no New folder row")
        newFolder.tap()
        let field = app.textFields["new-folder-name"]
        XCTAssertTrue(field.waitForExistence(timeout: UIWait.standard), "the New folder sheet did not open")
        field.tap()
        field.typeText("Work")
        app.buttons["new-folder-create"].tap()

        awaitProbe(app, "value CONTAINS 'sent=folderSync'", "the new folder was never published")
    }
}
