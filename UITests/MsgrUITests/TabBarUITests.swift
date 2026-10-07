import XCTest

/// Launches the generated app on a simulator and checks the shell against the Main artboard's bottom bar.
final class TabBarUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testTabBarShowsExactlyChatsCallsStoriesSettingsInOrder() {
        let app = XCUIApplication()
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
        let app = XCUIApplication()
        app.launch()

        XCTAssertTrue(app.staticTexts["title-chats"].waitForExistence(timeout: 10), "Chats title never appeared")
        for tab in ["calls", "stories", "settings", "chats"] {
            app.tabBars.buttons["tab-\(tab)"].tap()
            XCTAssertTrue(app.staticTexts["title-\(tab)"].waitForExistence(timeout: 5), "\(tab) title never appeared")
        }
    }
}
