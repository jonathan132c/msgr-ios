import UIKit
import XCTest

/// MSGR-27.4-IOS AC3: a contact row, a member row, a story row, a menu item and a tab bar item each grow 1 pt on every
/// side while held, painted outside their bounds, with their neighbours' frames unchanged mid-hold, and restore on
/// release. The menu item and the tab item are UIKit's own views, painted by MsgrDesign's `MsgrNativePressPaint`.
@MainActor
extension PressRowFeedbackUITests {
    func testContactRowGrowsOnePointWithoutMovingItsNeighbours() throws {
        let app = MsgrLaunch.app(arguments: [
            "-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "empty",
            "-msgr-ui-test-contacts", "fixture", "-msgr-ui-test-press-probe",
        ])
        let compose = app.buttons["chats-new-message"]
        XCTAssertTrue(compose.waitForExistence(timeout: UIWait.standard))
        compose.tap()
        let find = app.buttons["new-message-find-contacts"]
        XCTAssertTrue(find.waitForExistence(timeout: UIWait.standard))
        find.tap()
        let proceed = app.buttons["find-contacts-continue"]
        XCTAssertTrue(proceed.waitForExistence(timeout: UIWait.standard))
        proceed.tap()
        let row = app.buttons["find-contacts-row"]
        XCTAssertTrue(row.waitForExistence(timeout: UIWait.standard))
        try assertHeldRow(
            row,
            traceID: "find-contacts-row-0",
            siblings: [app.staticTexts["find-contacts-explanation"]],
            restFill: .none,
            in: app
        )
        XCTAssertTrue(row.exists, "dragging off the row must not open the conversation")
    }

    /// The member rows a person can press are Add members' rows (Group info's roster rows take no tap).
    func testMemberRowGrowsOnePointWithoutMovingItsNeighbours() throws {
        let app = Self.chatsApp(extra: ["-msgr-ui-test-group-role", "admin"])
        let group = app.buttons["chat-row-tenants-union-group"]
        XCTAssertTrue(group.waitForExistence(timeout: UIWait.standard))
        group.tap()
        let header = app.descendants(matching: .any)["conversation-group-info"].firstMatch
        XCTAssertTrue(header.waitForExistence(timeout: UIWait.standard))
        header.tap()
        let add = app.descendants(matching: .any)["group-add-members"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: UIWait.standard))
        for _ in 0 ..< 6 where !add.isHittable {
            app.swipeUp()
        }
        add.tap()
        let title = app.descendants(matching: .any)["add-members-title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: UIWait.standard))
        let rows = try Self.rows(app.descendants(matching: .any), prefix: "add-members-row-", in: app)
        XCTAssertTrue(rows[1].isEnabled, "the held member row can be pressed")
        try assertHeldRow(rows[1], siblings: [rows[0], rows[2]], restFill: .none, in: app)
    }

    func testStoryRowGrowsOnePointWithoutMovingItsNeighbours() throws {
        let app = MsgrLaunch.app(arguments: [
            "-msgr-ui-test-keychain", "registered", "-msgr-ui-test-stories", "-msgr-ui-test-press-probe",
        ])
        let stories = app.tabBars.buttons["tab-stories"]
        XCTAssertTrue(stories.waitForExistence(timeout: UIWait.standard))
        stories.tap()
        let rows = try Self.rows(app.buttons, prefix: "stories-row-", in: app)
        try assertHeldRow(rows[1], siblings: [rows[0], rows[2]], restFill: .none, in: app)
    }

    func testContextMenuItemGrowsOnePointWithoutMovingItsNeighbour() throws {
        let app = MsgrLaunch.app(arguments: [
            "-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "artboard", "-msgr-ui-test-press-probe",
        ])
        let chat = app.buttons["chat-row-jonas-reyes"]
        XCTAssertTrue(chat.waitForExistence(timeout: UIWait.standard))
        chat.press(forDuration: 1)
        let items = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'msgr-menu-'"))
        XCTAssertTrue(items.firstMatch.waitForExistence(timeout: UIWait.standard), "the row's menu never opened")
        let actions = items.allElementsBoundByIndex.sorted { $0.frame.minY < $1.frame.minY }
        XCTAssertGreaterThanOrEqual(actions.count, 2, "the menu lists a neighbour for the held item")
        // Lifting on the item selects it, as a person would; the trace still records its held and restored paint.
        try assertHeldRow(
            actions[0], siblings: Array(actions.dropFirst()), restFill: .none, liftInPlace: true, in: app
        )
    }

    func testTabBarItemGrowsOnePointWithoutMovingTheOtherTabs() throws {
        let app = MsgrLaunch.app(arguments: [
            "-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "artboard", "-msgr-ui-test-press-probe",
        ])
        let calls = app.tabBars.buttons["tab-calls"]
        XCTAssertTrue(calls.waitForExistence(timeout: UIWait.standard))
        let others = app.tabBars.buttons.allElementsBoundByIndex.filter { $0.identifier != "tab-calls" }
        XCTAssertGreaterThanOrEqual(others.count, 2, "the tab bar has neighbours for Calls")
        // UIKit's tab item view need not span the accessibility frame, so its size is not compared to it.
        try assertHeldRow(calls, siblings: others, restFill: .none, checksSize: false, in: app)
        XCTAssertTrue(app.staticTexts["title-chats"].exists, "dragging off the tab must not select it")
    }
}
