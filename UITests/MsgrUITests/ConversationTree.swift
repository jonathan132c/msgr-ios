import XCTest

/// The conversation screen's accessibility reads, NARROWED to the parts a regression measures (MSGR-24.2-IOS).
///
/// The scrolling, relayout, spacing and motion regressions poll the screen many times a second over 84-row fixtures.
/// Each `app.snapshot()` they used to take serialized the WHOLE tree — navigation chrome, the keyboard's keys and every
/// row — and XCTest's in-process automation support logs per element it serializes and matches; that volume drove the
/// app into the unified-logging quarantine that crashed it. Every polling read now goes through here instead:
///
/// - `messageList(in:)` snapshots ONLY the message list's subtree (every bubble, system row, body and the typing row
///   live inside it), and
/// - `chrome(in:)` reads the few elements around the list one by one: the composer bar's and the Back button's own
///   subtrees, the keyboard (only while one exists) and the app's frame — never the tree that holds them.
///
/// A one-off whole-tree read that a single assertion or a failure's evidence needs (the typing row's "exposed only
/// once" check, `RelayoutReachFailure`'s teardown hierarchy) stays a whole-tree read: it runs once, never in a loop.
@MainActor
enum ConversationTree {
    static let listIdentifier = "conversation-messages"

    /// The message list and the frames around it, read in one pass (nil while the conversation is not on screen).
    struct Chrome {
        var composerBar: CGRect
        var header: CGRect
        /// An ON-SCREEN keyboard only: after a dismissal the simulator can keep the keyboard element in the tree,
        /// parked below the window, so its existence alone does not mean it is up (measured on iOS 17.5).
        var keyboard: CGRect?
        var window: CGRect
    }

    /// The message list's own subtree, or nil while it is not laid out (or the snapshot failed).
    static func messageList(in app: XCUIApplication) -> (any XCUIElementSnapshot)? {
        try? app.scrollViews[listIdentifier].firstMatch.snapshot()
    }

    /// The composer bar, the header's Back button, the on-screen keyboard and the window, each from its own scoped
    /// read; nil while the composer bar or Back is not there.
    static func chrome(in app: XCUIApplication) -> Chrome? {
        guard let composerBar = frame(of: app.descendants(matching: .any)["conversation-composer-bar"].firstMatch),
              let header = frame(of: app.descendants(matching: .any)["conversation-back"].firstMatch)
        else { return nil }
        let window = app.frame
        // `exists` answers at once; a snapshot of a missing element retries for about two seconds, and the keyboard
        // is missing in most of these polls, which pushed time-bounded reads (the typing row's 15 s life) past their
        // bound.
        let keyboardElement = app.keyboards.firstMatch
        let keyboard = keyboardElement.exists ? frame(of: keyboardElement).flatMap { frame in
            frame.height > 0 && frame.minY < window.maxY - 1 ? frame : nil
        } : nil
        return Chrome(composerBar: composerBar, header: header, keyboard: keyboard, window: window)
    }

    /// Every node of `root`'s subtree, root first.
    static func nodes(_ root: any XCUIElementSnapshot) -> [any XCUIElementSnapshot] {
        var all: [any XCUIElementSnapshot] = []
        var stack: [any XCUIElementSnapshot] = [root]
        while let node = stack.popLast() {
            all.append(node)
            stack.append(contentsOf: node.children)
        }
        return all
    }

    /// `element`'s frame from a snapshot of its own subtree; nil while it does not exist.
    private static func frame(of element: XCUIElement) -> CGRect? {
        (try? element.snapshot())?.frame
    }
}
