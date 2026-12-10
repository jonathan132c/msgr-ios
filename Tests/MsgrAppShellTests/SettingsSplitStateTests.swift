@testable import MsgrAppShell
import XCTest

/// MSGR-32.7-IOS: the regular-width Settings split's navigation state on the ONE `ShellState`.
@MainActor
final class SettingsSplitStateTests: XCTestCase {
    func testPrivacyIsSelectedByDefaultWithNothingPushed() {
        let state = ShellState()
        XCTAssertEqual(state.settingsPage, .privacy)
        XCTAssertEqual(state.settingsDetailPath, [])
    }

    func testSelectingAPageShowsItsRootAndClearsTheDetailPath() {
        let state = ShellState()
        state.settingsDetailPath = [.username, .defaultTimer]
        state.selectSettingsPage(.notifications)
        XCTAssertEqual(state.settingsPage, .notifications)
        XCTAssertEqual(state.settingsDetailPath, [])
    }

    func testSelectingAPageLeavesTheCompactPathAlone() {
        let state = ShellState()
        state.settingsPath = [.privacy, .username]
        state.selectSettingsPage(.appearance)
        XCTAssertEqual(state.settingsPath, [.privacy, .username])
    }

    func testLeavingSettingsReturnsToChats() {
        let state = ShellState()
        state.selection = .settings
        state.leaveSettings()
        XCTAssertEqual(state.selection, .chats)
    }

    func testOpeningTheProfileSetsItInBothLayouts() {
        let state = ShellState()
        state.settingsDetailPath = [.defaultTimer]
        state.openProfile()
        XCTAssertEqual(state.selection, .settings)
        XCTAssertEqual(state.settingsPath, [.profile])
        XCTAssertEqual(state.settingsPage, .profile)
        XCTAssertEqual(state.settingsDetailPath, [])
    }
}
