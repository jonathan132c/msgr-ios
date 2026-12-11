import XCTest

/// MSGR-32.13-IOS AC2, the iPad UI pass: a linked iPad (device id 2, the shell's DEBUG in-process "phone") shows
/// "Syncing with your phone" over the whole adaptive root until the importer's completion marker exists, then the
/// imported conversations are listed. The overlay's chunks go through the PRODUCTION importer over the launch's
/// throwaway SQLCipher store: `hold` withholds the last chunk until the `ui-test-initial-sync-release` probe is tapped,
/// so the overlay is looked at before completion, with no fixed sleeps.
///
/// Measured, not just present: the overlay covers the whole window (the split view's sidebar and content columns), no
/// chat row is hittable under it, and once it is gone the regular layout is really there (the 248 pt sidebar) with
/// the imported rows hittable. Phone-only conversations (the blocked request) stay unlisted. An iPhone destination
/// skips: the overlay is covered by the XCTest unit suites there; the device check lives only in this test target.
final class IPadInitialSyncUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testTheOverlayCoversTheSplitViewUntilTheImportCompletesThenTheImportedChatsAreListed() throws {
        try XCTSkipUnless(
            UIDevice.current.userInterfaceIdiom == .pad,
            "the overlay over the split view is asserted on the iPad pass only"
        )
        let app = MsgrLaunch.app(arguments: [
            "-msgr-ui-test-keychain", "registered",
            "-msgr-ui-test-chats", "empty",
            "-msgr-ui-test-initial-sync", "hold",
        ])

        // While syncing: the title, the cover over the whole window, and nothing underneath reachable.
        let overlay = element(in: app, "initial-sync-overlay")
        XCTAssertTrue(overlay.waitForExistence(timeout: UIWait.standard), "the sync overlay never appeared")
        XCTAssertEqual(element(in: app, "initial-sync-title").label, "Syncing with your phone")
        let window = app.windows.firstMatch.frame
        XCTAssertGreaterThan(window.width, 600, "this is not a regular-width iPad layout")
        XCTAssertTrue(overlay.frame.contains(window.insetBy(dx: 1, dy: 1)), "the overlay does not cover the window")
        for id in ["chat-row-conv-alice", "chat-row-conv-group", "sidebar-chats"] {
            let beneath = element(in: app, id)
            XCTAssertFalse(beneath.exists && beneath.isHittable, "\(id) is reachable under the overlay")
        }
        XCTAssertFalse(app.tabBars.firstMatch.exists, "the compact tab bar shows at regular width")

        // The completion marker, not the request, dismisses it: the last chunk is delivered, bounded, by the probe.
        let release = element(in: app, "ui-test-initial-sync-release")
        XCTAssertTrue(release.waitForExistence(timeout: UIWait.standard), "the release probe is missing")
        release.tap()
        wait(until: "the overlay is dismissed by completion", overlay, matches: "exists == false")
        XCTAssertFalse(element(in: app, "initial-sync-title").exists)

        // After: the regular layout really drew and the imported chats are listed (the blocked request is not).
        let sidebar = element(in: app, "sidebar")
        XCTAssertTrue(sidebar.waitForExistence(timeout: UIWait.standard), "the split view never appeared")
        XCTAssertEqual(sidebar.frame.width, 248, accuracy: 2, "the sidebar is not the 248 pt regular column")
        for id in ["chat-row-conv-alice", "chat-row-conv-group", "chat-row-note-to-self"] {
            let row = element(in: app, id)
            XCTAssertTrue(row.waitForExistence(timeout: UIWait.standard), "\(id) was not listed after the import")
            XCTAssertTrue(row.isHittable, "\(id) is still blocked after the overlay went")
        }
        XCTAssertFalse(element(in: app, "chat-row-conv-cara").exists, "a blocked pending request was listed")
        XCTAssertTrue(element(in: app, "sidebar-chats").isHittable)
    }

    @MainActor
    private func element(in app: XCUIApplication, _ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    @MainActor
    private func wait(until description: String, _ element: XCUIElement, matches format: String) {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: format), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: UIWait.standard), .completed, description)
    }
}
