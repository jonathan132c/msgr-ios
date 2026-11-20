@testable import MsgrAppShell
import XCTest

@MainActor
final class StoryTabTests: XCTestCase {
    func testVisibleTabsSelectionRepairAndIdentifiersFollowPersistedChoice() {
        let enabled = MsgrTab.visible(storiesEnabled: true)
        let disabled = MsgrTab.visible(storiesEnabled: false)
        XCTAssertEqual(enabled, [.chats, .calls, .stories, .settings])
        XCTAssertEqual(disabled, [.chats, .calls, .settings])
        XCTAssertEqual(MsgrTab.repairedSelection(.stories, visible: disabled), .chats)
        XCTAssertEqual(MsgrTab.repairedSelection(.settings, visible: disabled), .settings)
        XCTAssertEqual(TabBarIdentifiers.identifiers(for: disabled), ["tab-chats", "tab-calls", "tab-settings"])
        XCTAssertEqual(TabBarIdentifiers.identifiers(for: enabled), [
            "tab-chats", "tab-calls", "tab-stories", "tab-settings",
        ])
    }
}
