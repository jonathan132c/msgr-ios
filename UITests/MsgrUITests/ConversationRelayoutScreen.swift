import XCTest

/// One accessibility snapshot of the mixed-history list (MSGR-4.13-IOS): the list's frame, every message element that
/// intersects it (bubbles and system lines, whatever their id), and the "Mixed history <n>" rows among them by n — as
/// an ARRAY, so a row drawn twice in one layout shows up twice.
/// Drives the mixed-history fixture (`-msgr-ui-test-scroll mixed`: 84 rows of seven shapes after the artboard chat,
/// "Mixed history 83" — a pending outgoing line — the newest) through the real conversation screen. Gestures and the
/// keyboard reuse `ConversationScrollingScreen`; settling is the same signal (consecutive equal snapshots, bounded),
/// never a fixed sleep.
@MainActor
struct ConversationRelayoutScreen {
    nonisolated static let count = 84
    nonisolated static let newest = count - 1
    /// The newest image placeholder (shape 5 of 7).
    nonisolated static let newestPlaceholder = 82
    nonisolated static let labelPrefix = "Mixed history "
    /// How many drags a sweep to one end may take before it fails.
    nonisolated static let sweepLimit = 40
    /// The largest share of the list's height that may be left without any message once motion settled. The tallest
    /// mixed row (the image placeholder) is well under half a phone's list; a blank viewport is all of it.
    nonisolated static let blankFraction: CGFloat = 0.5

    let app: XCUIApplication
    let scrolling: ConversationScrollingScreen
    var reachFailure: RelayoutReachFailure?

    static func open(file: StaticString = #filePath, line: UInt = #line) -> ConversationRelayoutScreen {
        let app = XCUIApplication()
        app.launchArguments += [
            "-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "conversation",
            "-msgr-ui-test-scroll", "mixed",
        ]
        app.launch()
        let screen = ConversationRelayoutScreen(app: app, scrolling: ConversationScrollingScreen(app: app))
        screen.enterConversation(file: file, line: line)
        return screen
    }

    /// Taps Mara's chat row (from the chat list) and waits for the newest mixed row.
    func enterConversation(file: StaticString = #filePath, line: UInt = #line) {
        let row = app.buttons["chat-row-mara-okafor"]
        XCTAssertTrue(row.waitForExistence(timeout: 10), "Mara's chat row never appeared", file: file, line: line)
        row.tap()
        XCTAssertTrue(
            app.staticTexts["message-body-mixed-history-\(Self.newest)"].waitForExistence(timeout: 10),
            "the mixed history's newest message never appeared",
            file: file,
            line: line
        )
    }

    /// Back to the chat list, without relaunching the app.
    func leaveConversation(file: StaticString = #filePath, line: UInt = #line) {
        app.buttons["conversation-back"].tap()
        XCTAssertTrue(
            app.buttons["chat-row-mara-okafor"].waitForExistence(timeout: 10),
            "the chat list never came back",
            file: file,
            line: line
        )
    }

    // MARK: Reading the layout

    /// One stable, drawn snapshot within the existing deadline, including partially visible messages.
    func settled(_ note: String, file: StaticString = #filePath, line: UInt = #line) -> RelayoutLayout {
        let result = RelayoutSettling.wait(snapshot: snapshot)
        if result.firstEmpty != nil || result.settled == nil {
            let first = result.firstEmpty.map { "First empty: \($0.summary)" } ?? "No empty snapshot"
            let text = ([first] + result.history.map(\.summary)).joined(separator: "\n")
            let attachment = XCTAttachment(string: text)
            attachment.name = "Relayout settling: \(note)"
            attachment.lifetime = .keepAlways
            XCTContext.runActivity(named: "Relayout settling evidence") { $0.add(attachment) }
        }
        guard let settled = result.settled else {
            XCTFail(
                "the relayout never settled drawn after \(note): \(result.last?.summary ?? "no snapshot")",
                file: file,
                line: line
            )
            return result.last ?? RelayoutLayout(list: .zero, messageFrames: [], mixedIndices: [])
        }
        return settled
    }

    func snapshot() -> RelayoutLayout? {
        guard let root = try? app.snapshot() else { return nil }
        var list: CGRect?
        var composer: CGRect?
        var header: CGRect?
        var keyboard: CGRect?
        var frames: [CGRect] = []
        var labelled: [(Int, CGRect)] = []
        var stack: [any XCUIElementSnapshot] = [root]
        while let node = stack.popLast() {
            stack.append(contentsOf: node.children)
            let id = node.identifier
            if id == "conversation-messages", node.elementType == .scrollView {
                list = node.frame
            } else if id == "conversation-composer-bar" {
                composer = node.frame
            } else if id == "conversation-back" {
                header = node.frame
            } else if id.hasPrefix("message-bubble-") || id.hasPrefix("message-system-") {
                frames.append(node.frame)
            }
            if node.elementType == .keyboard, node.frame.height > 0, node.frame.minY < root.frame.maxY - 1 {
                keyboard = node.frame
            }
            let isMessageText = id.hasPrefix("message-body-") || id.hasPrefix("message-system-")
            if isMessageText, let index = Self.mixedIndex(node.label) {
                labelled.append((index, node.frame))
            }
        }
        guard let list, let composer, let header else { return nil }
        let inside = { (frame: CGRect) in frame.width > 0 && frame.height > 0 && frame.intersects(list) }
        return RelayoutLayout(
            list: list,
            messageFrames: frames.filter(inside).map { $0.intersection(list) },
            mixedIndices: labelled.filter { inside($0.1) }.map(\.0),
            stabilityFrames: [composer, header, keyboard ?? .zero, root.frame]
        )
    }

    /// n of a "Mixed history <n>…" label, or nil.
    nonisolated static func mixedIndex(_ label: String) -> Int? {
        guard label.hasPrefix(labelPrefix) else { return nil }
        return Int(label.dropFirst(labelPrefix.count).prefix { $0.isNumber })
    }

    // MARK: Gestures

    /// One drag on the list's middle column between two fractions of its height.
    func drag(from start: CGFloat, to end: CGFloat, velocity: XCUIGestureVelocity, hold: TimeInterval = 0) {
        guard let list = snapshot()?.list else { return }
        scrolling.drag(
            x: list.midX,
            from: list.minY + list.height * start,
            to: list.minY + list.height * end,
            hold: hold,
            velocity: velocity
        )
    }

    /// Drags the list until mixed message `index` is on screen, each step toward it as the settled layout says (older
    /// when every visible mixed message is newer, newer otherwise — also from the artboard rows above the history),
    /// asserting every settled step is drawn and adding every visible mixed index to `seen`. `.fast` flings; `.slow`
    /// drags are held before release, so they leave no momentum and consecutive steps overlap — a `.slow` sweep sees
    /// every row it passes. After the first overshoot the steps are slow. Fails after `sweepLimit` drags.
    @discardableResult
    func reach(
        _ index: Int,
        seen: inout Set<Int>,
        velocity: XCUIGestureVelocity = .fast,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> RelayoutLayout {
        var layout = settled("before reaching message \(index)", file: file, line: line)
        var drags = 0
        var speed = velocity
        var lastTowardOlder: Bool?
        while !layout.visibleMixed.contains(index), drags < Self.sweepLimit {
            seen.formUnion(layout.visibleMixed)
            assertDrawn(layout, "reaching message \(index)", file: file, line: line)
            let towardOlder = (layout.visibleMixed.min() ?? -1) > index
            if let lastTowardOlder, lastTowardOlder != towardOlder {
                speed = .slow
            }
            lastTowardOlder = towardOlder
            let hold: TimeInterval = speed == .slow ? 0.3 : 0
            if towardOlder {
                drag(from: 0.25, to: 0.85, velocity: speed, hold: hold)
            } else {
                drag(from: 0.85, to: 0.25, velocity: speed, hold: hold)
            }
            drags += 1
            layout = settled("drag \(drags) toward message \(index)", file: file, line: line)
        }
        seen.formUnion(layout.visibleMixed)
        if !layout.visibleMixed.contains(index) {
            reachFailure?.record(target: index, drags: drags, layout: layout)
        }
        XCTAssertTrue(
            layout.visibleMixed.contains(index),
            "message \(index) never came on screen after \(drags) drags: \(layout.summary)",
            file: file,
            line: line
        )
        return layout
    }

    /// Overscrolls the end the list rests at and lets it bounce back: a fast drag pulling past the edge, released
    /// with no hold.
    func bounce(atTop: Bool) {
        if atTop {
            drag(from: 0.15, to: 0.95, velocity: .fast)
        } else {
            drag(from: 0.85, to: 0.05, velocity: .fast)
        }
    }

    /// Quick back-and-forth drags: up, down, up again before the previous deceleration ends.
    func reverse() {
        drag(from: 0.3, to: 0.7, velocity: .fast)
        drag(from: 0.7, to: 0.3, velocity: .fast)
        drag(from: 0.35, to: 0.65, velocity: .fast)
    }

    /// Sends `event` through the composer (`UITestConversationMessaging.Event`: applied in place, nothing is sent and
    /// no message is added), then takes the keyboard down with an interactive dismissal. Returns when Send was tapped.
    @discardableResult
    func perform(event: String, file: StaticString = #filePath, line: UInt = #line) -> Date {
        let sent = send(event: event, file: file, line: line)
        let shown = scrolling.settled("sending \(event)", file: file, line: line)
        scrolling.dismissKeyboardByDragging(from: scrolling.dragStartY(shown), in: shown)
        let hidden = scrolling.waitForKeyboardHidden()
        XCTAssertTrue(hidden, "the keyboard stayed up after \(event)", file: file, line: line)
        return sent
    }

    /// Types `event` into the composer and taps Send, leaving the keyboard up. Returns the moment just before the tap
    /// (never later than the app applies the event).
    @discardableResult
    func send(event: String, file: StaticString = #filePath, line: UInt = #line) -> Date {
        scrolling.showKeyboard(file: file, line: line)
        scrolling.composer.typeText(event)
        let sent = Date()
        app.buttons["conversation-send"].tap()
        return sent
    }

    // MARK: Assertions

    /// The list shows messages: at least one mixed or artboard message, no stretch of the list wider than half its
    /// height left blank, and no row drawn twice.
    func assertDrawn(_ layout: RelayoutLayout, _ note: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertGreaterThan(layout.list.height, 0, "no message list after \(note)", file: file, line: line)
        XCTAssertFalse(
            layout.messageFrames.isEmpty,
            "a blank list after \(note): \(layout.summary)",
            file: file,
            line: line
        )
        XCTAssertLessThan(
            layout.largestUncoveredGap,
            layout.list.height * Self.blankFraction,
            "a blank stretch of the list after \(note): \(layout.summary)",
            file: file,
            line: line
        )
        XCTAssertEqual(
            layout.duplicates,
            [],
            "a row drawn twice after \(note): \(layout.summary)",
            file: file,
            line: line
        )
    }
}
