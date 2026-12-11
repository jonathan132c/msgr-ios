import XCTest

/// MSGR-32.1-IOS AC5, the iPad UI pass (`make uitest-ipad`): on an iPad simulator a signed-in launch shows the regular
/// layout — the 248 pt sidebar listing Chats, Calls, Stories and Settings (design/msgr/iPadMain.dc.html) — and tapping
/// each destination shows its existing screen in the content column; Hide sidebar / Show sidebar collapses it to the
/// two-column layout and back.
///
/// It runs full screen, where an iPad is always horizontally regular. On an iPhone destination (the focused iPhone
/// pass may select it) the shell is compact by design, so the suite skips there rather than asserting a layout the
/// device never shows. The device check lives only in this test target: app code decides by the size class alone.
final class IPadShellUITests: XCTestCase {
    private static let destinations = ["chats", "calls", "stories", "settings"]

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testTheSidebarListsChatsCallsStoriesAndSettingsAndEachOpensItsScreen() throws {
        let app = try Self.registeredPadApp()
        let rows = Self.destinations.map { element(in: app, "sidebar-\($0)") }
        for (row, destination) in zip(rows, Self.destinations) {
            XCTAssertTrue(row.waitForExistence(timeout: UIWait.standard), "the sidebar has no \(destination) row")
            XCTAssertGreaterThanOrEqual(row.frame.height, 44, "\(destination) row is under the 44 pt target")
        }
        XCTAssertEqual(rows.map(\.label), ["Chats", "Calls", "Stories", "Settings"])
        XCTAssertEqual(rows.map(\.frame.minY), rows.map(\.frame.minY).sorted(), "the rows are out of design order")
        XCTAssertTrue(element(in: app, "sidebar-profile").exists, "the profile row is missing")
        XCTAssertFalse(app.tabBars.firstMatch.exists, "the compact tab bar is shown at regular width")
        // MSGR-32.2-IOS: an iPad is a linked device; its footer is pinned below the rows at the sidebar's bottom.
        let footer = element(in: app, "sidebar-linked-footer")
        let sidebar = element(in: app, "sidebar")
        XCTAssertTrue(footer.waitForExistence(timeout: UIWait.standard), "the linked-device footer is missing")
        XCTAssertEqual(footer.label, "This iPad is a linked device. Messages are end-to-end encrypted.")
        XCTAssertGreaterThan(footer.frame.minY, rows.map(\.frame.maxY).max() ?? 0, "the footer is not below the rows")
        XCTAssertLessThanOrEqual(footer.frame.maxY, sidebar.frame.maxY, "the footer is outside the sidebar")
        XCTAssertGreaterThan(footer.frame.minY, sidebar.frame.midY, "the footer is not pinned to the bottom")

        // Chats is selected at launch; each row then shows its own screen in the content column.
        XCTAssertTrue(app.staticTexts["title-chats"].waitForExistence(timeout: UIWait.standard))
        for destination in ["calls", "stories", "settings"] {
            element(in: app, "sidebar-\(destination)").tap()
            XCTAssertTrue(
                app.staticTexts["title-\(destination)"].waitForExistence(timeout: UIWait.standard),
                "tapping \(destination) did not show its screen"
            )
        }
        // MSGR-32.7-IOS: Settings takes the whole window (no sidebar), and "< Chats" brings the columns back.
        element(in: app, "settings-split-back").tap()
        XCTAssertTrue(
            app.staticTexts["title-chats"].waitForExistence(timeout: UIWait.standard),
            "leaving Settings did not show Chats"
        )
        XCTAssertTrue(element(in: app, "sidebar-chats").isHittable, "leaving Settings did not bring the sidebar back")
    }

    @MainActor
    func testHideSidebarCollapsesToTwoColumnsAndShowSidebarBringsItBack() throws {
        let app = try Self.registeredPadApp()
        let chats = element(in: app, "sidebar-chats")
        let toggle = element(in: app, "sidebar-toggle")
        XCTAssertTrue(chats.waitForExistence(timeout: UIWait.standard), "the sidebar never appeared")
        XCTAssertTrue(toggle.waitForExistence(timeout: UIWait.standard), "the sidebar toggle never appeared")
        XCTAssertEqual(toggle.label, "Hide sidebar")
        XCTAssertGreaterThanOrEqual(toggle.frame.width, 44)
        XCTAssertGreaterThanOrEqual(toggle.frame.height, 44)

        toggle.tap()
        wait(until: "the sidebar is hidden", chats, matches: "exists == false OR hittable == false")
        XCTAssertEqual(toggle.label, "Show sidebar")
        XCTAssertTrue(app.staticTexts["title-chats"].exists, "hiding the sidebar lost the content column")

        toggle.tap()
        wait(until: "the sidebar is shown again", chats, matches: "exists == true AND hittable == true")
        XCTAssertEqual(toggle.label, "Hide sidebar")
    }

    @MainActor
    func testOpeningAndDeletingAConversationRestoresTheDetailPrompt() throws {
        let app = try Self.registeredPadApp(extraArguments: [
            "-msgr-ui-test-chats",
            "conversation",
            "-msgr-ui-test-local-chat-deletion",
        ])
        let prompt = app.staticTexts["split-detail-placeholder"]
        let chat = app.buttons["chat-row-mara-okafor"]
        XCTAssertTrue(prompt.waitForExistence(timeout: UIWait.standard))
        XCTAssertEqual(prompt.label, "Select or start a new conversation")
        XCTAssertTrue(chat.waitForExistence(timeout: UIWait.standard))

        chat.tap()
        // MSGR-32.12-IOS: the conversation column has no Back button; the column itself is the signal.
        XCTAssertTrue(element(in: app, "split-conversation-column").waitForExistence(timeout: UIWait.standard))
        XCTAssertTrue(chat.isHittable, "the chat list stays in its own column")
        XCTAssertFalse(prompt.exists)

        chat.press(forDuration: 1)
        let delete = element(in: app, "msgr-menu-delete-chat")
        XCTAssertTrue(delete.waitForExistence(timeout: UIWait.standard))
        delete.tap()
        let confirm = app.alerts.buttons["Delete for me"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: UIWait.standard))
        confirm.tap()

        XCTAssertTrue(prompt.waitForExistence(timeout: UIWait.standard))
        XCTAssertFalse(chat.exists)
    }

    /// The signed-in launch, on an iPad destination only (skipped before launching anywhere else).
    @MainActor
    private static func registeredPadApp(extraArguments: [String] = []) throws -> XCUIApplication {
        try XCTSkipUnless(
            UIDevice.current.userInterfaceIdiom == .pad,
            "the regular sidebar layout is asserted on the iPad pass only"
        )
        return MsgrLaunch.app(arguments: ["-msgr-ui-test-keychain", "registered"] + extraArguments)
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
