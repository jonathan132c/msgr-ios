@testable import MsgrAppShell
import MsgrChatsFeature
import MsgrDesign
import UIKit
import XCTest

/// MSGR-32.3-IOS AC3: the Chats commands are registered as keyboard shortcuts with the system, which is what the iPad
/// shortcut overlay (hold ⌘) lists. The adaptive shell is hosted at the literal regular width (`SplitShellHarness`)
/// and every `UIKeyCommand` reachable in its controller and view hierarchy — SwiftUI's `.keyboardShortcut` buttons
/// surface as key commands there — must include ⌘N and ⌘F, each with the title the overlay shows
/// (`ChatListKeyboardShortcut.title`).
@MainActor
final class SplitChatsKeyCommandsTests: XCTestCase {
    private var harness: SplitShellHarness?

    override func tearDown() async throws {
        harness?.tearDown()
        harness = nil
    }

    func testTheFourCommandsAreRegisteredWithTheirTitlesForTheShortcutOverlay() async throws {
        let harness = try SplitShellHarness()
        self.harness = harness
        await waitForProbe("the shell is laid out with the four commands") {
            ChatListKeyboardShortcut.allCases.allSatisfy { MsgrTestProbe.actions[$0.probeID] != nil }
        }

        // ⌘[ and ⌘] are not asserted here: UIKit's own navigation commands share those keys (one reads back as a
        // key command with no title, the other is not listed), so the hierarchy cannot tell ours from UIKit's.
        // `IPadKeyboardShortcutsUITests` fires both as hardware key events and sees the chat change instead.
        let commands = Self.keyCommands(in: harness.window)
        for shortcut in ChatListKeyboardShortcut.allCases where shortcut.key.character.isLetter {
            let key = String(shortcut.key.character)
            let match = commands.first { $0.input == key && $0.modifierFlags == .command }
            let found = try XCTUnwrap(match, "⌘\(key) is not registered; found \(Self.describe(commands))")
            let title = [found.title, found.discoverabilityTitle ?? ""].first { !$0.isEmpty }
            XCTAssertEqual(title, shortcut.title, "⌘\(key) is listed under another title")
        }
    }

    /// Every key command on every responder in `window`'s controller and view tree, each responder's chain followed.
    private static func keyCommands(in window: UIWindow) -> [UIKeyCommand] {
        var seen = Set<ObjectIdentifier>()
        var found: [UIKeyCommand] = []

        func visit(_ responder: UIResponder?) {
            var current = responder
            while let item = current, seen.insert(ObjectIdentifier(item)).inserted {
                found += item.keyCommands ?? []
                current = item.next
            }
        }

        func walk(_ view: UIView) {
            visit(view)
            view.subviews.forEach(walk)
        }

        func walk(_ controller: UIViewController) {
            visit(controller)
            walk(controller.view)
            controller.children.forEach(walk)
            if let presented = controller.presentedViewController {
                walk(presented)
            }
        }

        visit(window)
        visit(window.windowScene)
        visit(UIApplication.shared)
        if let root = window.rootViewController {
            walk(root)
        }
        return found
    }

    private static func describe(_ commands: [UIKeyCommand]) -> String {
        commands.map { "\($0.modifierFlags.rawValue)+\($0.input ?? "nil") \($0.title)" }.joined(separator: ", ")
    }
}
