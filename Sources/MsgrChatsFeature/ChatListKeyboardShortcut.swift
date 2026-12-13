import SwiftUI

/// The regular layout's four hardware-keyboard commands (MSGR-32.3-IOS, design/msgr/iPadMain.dc.html): the ONE place
/// their keys, modifiers and titles are spelled. The shell turns each case into a `.keyboardShortcut` button, so the
/// system's shortcut overlay (hold ⌘) lists the titles; the New message tooltip and the ⌘F hint read the same keys.
public enum ChatListKeyboardShortcut: String, CaseIterable, Sendable {
    case newMessage
    case search
    case previousChat
    case nextChat

    /// The command's title in the shortcut overlay.
    public var title: String {
        switch self {
        case .newMessage: "New message"
        case .search: "Search"
        case .previousChat: "Previous chat"
        case .nextChat: "Next chat"
        }
    }

    /// The key pressed with ⌘.
    public var key: KeyEquivalent {
        switch self {
        case .newMessage: "n"
        case .search: "f"
        case .previousChat: "["
        case .nextChat: "]"
        }
    }

    /// Every command is ⌘ + its key.
    public var modifiers: EventModifiers {
        .command
    }

    public var shortcut: KeyboardShortcut {
        KeyboardShortcut(key, modifiers: modifiers)
    }

    /// The shortcut as it is printed ("⌘N", "⌘F", …): the New message tooltip and the ⌘F chip are built from it.
    public var glyph: String {
        "⌘" + String(key.character).uppercased()
    }

    /// The probe id the shell registers the command's action under (`shortcut-new-message`, …).
    public var probeID: String {
        switch self {
        case .newMessage: "shortcut-new-message"
        case .search: "shortcut-search"
        case .previousChat: "shortcut-previous-chat"
        case .nextChat: "shortcut-next-chat"
        }
    }
}

/// Which chat ⌘[ / ⌘] move to (MSGR-32.3-IOS): pure, over the visible rows in their displayed order.
public enum ChatListNavigation {
    /// The row `step` places from `selected` (-1 previous, +1 next), clamped at both ends (no wrap). With no
    /// selection, or one that is not among the visible rows (a filter hid it), next picks the first row and previous
    /// the last. An empty list has none.
    public static func adjacent(to selected: String?, in rowIDs: [String], step: Int) -> String? {
        guard !rowIDs.isEmpty else { return nil }
        guard let selected, let index = rowIDs.firstIndex(of: selected) else {
            return step < 0 ? rowIDs.last : rowIDs.first
        }
        let target = min(max(index + step, 0), rowIDs.count - 1)
        return rowIDs[target]
    }
}
