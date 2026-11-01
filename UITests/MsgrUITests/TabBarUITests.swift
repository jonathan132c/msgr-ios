import XCTest

/// Launches the generated app on a simulator and checks the shell against the Main artboard's bottom bar. The app
/// launches with the DEBUG-only seeded keychain (`-msgr-ui-test-keychain registered`) so it routes past registration.
final class TabBarUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testTabBarShowsExactlyChatsCallsStoriesSettingsInOrder() {
        let app = Self.registeredApp()
        app.launch()

        let tabBar = app.tabBars.firstMatch
        XCTAssertTrue(tabBar.waitForExistence(timeout: 10), "tab bar never appeared")
        let buttons = tabBar.buttons.allElementsBoundByIndex
        XCTAssertEqual(buttons.map(\.identifier), ["tab-chats", "tab-calls", "tab-stories", "tab-settings"])
        XCTAssertEqual(buttons.map(\.label), ["Chats", "Calls", "Stories", "Settings"])
        for button in buttons {
            XCTAssertGreaterThanOrEqual(button.frame.height, 44, button.identifier)
        }
    }

    @MainActor
    func testChatsIsSelectedAtLaunchAndEachTabShowsItsTitle() {
        let app = Self.registeredApp()
        app.launch()

        XCTAssertTrue(app.staticTexts["title-chats"].waitForExistence(timeout: 10), "Chats title never appeared")
        for tab in ["calls", "stories", "settings", "chats"] {
            app.tabBars.buttons["tab-\(tab)"].tap()
            XCTAssertTrue(
                app.staticTexts["title-\(tab)"].waitForExistence(timeout: UIWait.standard),
                "\(tab) title never appeared"
            )
            if tab == "calls" {
                // MSGR-8.8-IOS: the Calls tab is call history now, not a placeholder (no calls yet in this launch).
                let empty = app.descendants(matching: .any).matching(identifier: "calls-empty").firstMatch
                XCTAssertTrue(empty.waitForExistence(timeout: UIWait.standard), "the Calls tab is still a placeholder")
            }
        }
    }

    @MainActor
    private static func registeredApp() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-msgr-ui-test-keychain", "registered"]
        return app
    }
}
