import XCTest

/// MSGR-32.14-IOS AC3, the focused UI pass: a linked iPad (device id 2, the shell's DEBUG in-process "phone") receives
/// the phone's history decision on the retained link socket, holds it until the initial state's completion marker
/// exists, and only then runs the PRODUCTION importer over the launch's throwaway SQLCipher store — so the phone's
/// messages appear in the conversation the initial state created. `start-fresh` imports nothing; `corrupt` (one
/// ciphertext byte flipped) imports nothing and ends as its own outcome.
///
/// Idiom-neutral on purpose: the focused run's default destination is an iPhone, where the `IPad*` suites skip, and
/// everything asserted here — the probe's state, the order against the marker, the message text in its conversation —
/// is true on either idiom. The wait is on the probe's own predicate (`ui-test-history-import-state`), never a sleep.
/// Element presence only: this AC makes no layout claim.
final class LinkedHistoryImportUITests: XCTestCase {
    private static let marker = "History: hello from the phone"

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    private func launch(_ mode: String) -> XCUIApplication {
        MsgrLaunch.app(arguments: [
            "-msgr-ui-test-keychain", "registered",
            "-msgr-ui-test-chats", "empty",
            "-msgr-ui-test-initial-sync", "complete",
            "-msgr-ui-test-history-import", mode,
        ])
    }

    @MainActor
    private func element(in app: XCUIApplication, _ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    /// Waits (bounded) until the probe's label satisfies `format`; the label is its state word, then `afterMarker=…`.
    @MainActor
    private func awaitProbe(_ app: XCUIApplication, _ format: String, _ description: String) {
        let probe = element(in: app, "ui-test-history-import-state")
        XCTAssertTrue(probe.waitForExistence(timeout: UIWait.standard), "the history probe never appeared")
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: format), object: probe)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: UIWait.standard), .completed, description)
    }

    @MainActor
    private func openAlice(_ app: XCUIApplication) {
        let row = element(in: app, "chat-row-conv-alice")
        XCTAssertTrue(row.waitForExistence(timeout: UIWait.standard), "the initial state's conversation is missing")
        XCTAssertTrue(row.isHittable)
        row.tap()
    }

    @MainActor
    private func importedText(in app: XCUIApplication) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", Self.marker)).firstMatch
    }

    @MainActor
    func testTheHistoryLandsInItsConversationAfterTheInitialStateMarker() {
        let app = launch("transfer")

        awaitProbe(app, "label == 'imported afterMarker=true'", "the import did not run after the marker")

        openAlice(app)
        XCTAssertTrue(
            importedText(in: app).waitForExistence(timeout: UIWait.standard),
            "the phone's message did not appear in its conversation"
        )
    }

    @MainActor
    func testStartFreshImportsNothing() {
        let app = launch("start-fresh")

        awaitProbe(app, "label == 'startFresh'", "Start fresh was not the outcome")

        openAlice(app)
        XCTAssertTrue(
            element(in: app, "conversation-composer").waitForExistence(timeout: UIWait.standard),
            "the conversation did not open"
        )
        XCTAssertFalse(importedText(in: app).exists, "Start fresh imported history")
    }

    @MainActor
    func testACorruptArchiveImportsNothingAndEndsAsItsOwnOutcome() {
        let app = launch("corrupt")

        awaitProbe(app, "label BEGINSWITH 'digestMismatch' OR label BEGINSWITH 'decryptFailed'", "no corrupt outcome")

        openAlice(app)
        XCTAssertTrue(
            element(in: app, "conversation-composer").waitForExistence(timeout: UIWait.standard),
            "the conversation did not open"
        )
        XCTAssertFalse(importedText(in: app).exists, "a corrupt archive imported history")
    }
}
