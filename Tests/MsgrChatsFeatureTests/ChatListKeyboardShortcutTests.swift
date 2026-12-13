import MsgrChatsFeature
import SwiftUI
import XCTest

/// MSGR-32.3-IOS: the four hardware-keyboard commands of the Chats split view are ⌘N / ⌘F / ⌘[ / ⌘] with the titles the
/// iPad shortcut overlay lists, and ⌘[ / ⌘] move through the visible rows by `ChatListNavigation`.
final class ChatListKeyboardShortcutTests: XCTestCase {
    func testTheFourCommandsAreCommandPlusTheirKeyWithTheOverlaysTitles() {
        let keys: [ChatListKeyboardShortcut: KeyEquivalent] = [
            .newMessage: "n", .search: "f", .previousChat: "[", .nextChat: "]",
        ]
        let titles: [ChatListKeyboardShortcut: String] = [
            .newMessage: "New message", .search: "Search", .previousChat: "Previous chat", .nextChat: "Next chat",
        ]
        XCTAssertEqual(Set(ChatListKeyboardShortcut.allCases), Set(keys.keys))
        for command in ChatListKeyboardShortcut.allCases {
            let key = keys[command]
            XCTAssertEqual(command.key, key, "\(command) key")
            XCTAssertEqual(command.modifiers, .command, "\(command) modifiers")
            XCTAssertEqual(command.title, titles[command], "\(command) title")
            XCTAssertEqual(command.shortcut, key.map { KeyboardShortcut($0, modifiers: .command) }, "\(command)")
        }
    }

    func testEveryCommandHasItsOwnKeyTitleAndProbeID() {
        let commands = ChatListKeyboardShortcut.allCases
        XCTAssertEqual(Set(commands.map(\.title)).count, commands.count)
        XCTAssertEqual(Set(commands.map(\.probeID)).count, commands.count)
        XCTAssertEqual(
            commands.map(\.probeID),
            ["shortcut-new-message", "shortcut-search", "shortcut-previous-chat", "shortcut-next-chat"]
        )
    }

    func testEachCommandPrintsAsCommandPlusItsUppercasedKey() {
        XCTAssertEqual(ChatListKeyboardShortcut.allCases.map(\.glyph), ["⌘N", "⌘F", "⌘[", "⌘]"])
    }

    private let rows = ["mara", "self", "tenants", "dad", "family"]

    func testNextAndPreviousStepFromTheMiddle() {
        XCTAssertEqual(ChatListNavigation.adjacent(to: "tenants", in: rows, step: 1), "dad")
        XCTAssertEqual(ChatListNavigation.adjacent(to: "tenants", in: rows, step: -1), "self")
    }

    func testBothEndsClampInsteadOfWrapping() {
        XCTAssertEqual(ChatListNavigation.adjacent(to: "family", in: rows, step: 1), "family")
        XCTAssertEqual(ChatListNavigation.adjacent(to: "mara", in: rows, step: -1), "mara")
    }

    func testNoSelectionPicksTheFirstRowForNextAndTheLastForPrevious() {
        XCTAssertEqual(ChatListNavigation.adjacent(to: nil, in: rows, step: 1), "mara")
        XCTAssertEqual(ChatListNavigation.adjacent(to: nil, in: rows, step: -1), "family")
    }

    func testASelectionTheFilterHidIsTreatedAsNone() {
        XCTAssertEqual(ChatListNavigation.adjacent(to: "filtered-out", in: rows, step: 1), "mara")
        XCTAssertEqual(ChatListNavigation.adjacent(to: "filtered-out", in: rows, step: -1), "family")
    }

    func testAnEmptyListHasNoNeighbour() {
        XCTAssertNil(ChatListNavigation.adjacent(to: nil, in: [], step: 1))
        XCTAssertNil(ChatListNavigation.adjacent(to: "dad", in: [], step: -1))
    }

    func testASingleRowIsItsOwnNeighbour() {
        XCTAssertEqual(ChatListNavigation.adjacent(to: "only", in: ["only"], step: 1), "only")
        XCTAssertEqual(ChatListNavigation.adjacent(to: "only", in: ["only"], step: -1), "only")
    }
}
