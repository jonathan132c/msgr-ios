import XCTest

/// One instant of the conversation screen's geometry (MSGR-4.12-IOS), read from a single accessibility snapshot so
/// every frame belongs to the same layout: the message list, the composer bar, the header's Back button, the
/// keyboard (nil while hidden), the window, every FULLY visible `scroll-history-<n>` body by n, and every fully
/// visible message body (history or the artboard chat above it) by message id.
struct ConversationLayout: Equatable {
    var list: CGRect
    var composerBar: CGRect
    var header: CGRect
    var keyboard: CGRect?
    var window: CGRect
    var visible: [Int: CGRect]
    var bodies: [String: CGRect] = [:]
    /// The newest message's frame while it is laid out at all, fully visible or not (failure messages only).
    var newestFrame: CGRect?

    /// A body's position relative to the list's visible top edge (under the header, which never moves). Away from
    /// the newest message a resize keeps the scroll offset (measured on iOS 17.5: opening the keyboard left every
    /// visible message where it was), so this is the viewport-relative position a reader keeps.
    func offsetFromTop(_ id: String) -> CGFloat? {
        bodies[id].map { $0.minY - list.minY }
    }

    var newestVisible: Int? {
        visible.keys.max()
    }

    /// One line for a failure message.
    var summary: String {
        let keys = visible.keys.sorted()
        let range = keys.first.map { "\($0)…\(keys.last ?? $0)" } ?? "none"
        let keyboardText = keyboard.map { "\($0.integral)" } ?? "hidden"
        let newestText = newestFrame.map { "\($0.integral)" } ?? "not laid out"
        return "list \(list.integral) composer \(composerBar.integral) keyboard \(keyboardText) visible \(range) "
            + "newest \(newestText)"
    }
}

/// Drives the scroll fixture (`-msgr-ui-test-scroll`: 84 mixed-height history messages, `scroll-history-83` the
/// newest) through the real SwiftUI conversation screen. Settling is a SIGNAL: consecutive snapshots with identical
/// frames, bounded by a deadline — never a fixed sleep.
@MainActor
struct ConversationScrollingScreen {
    nonisolated static let newest = 83
    /// Long presses `reply(to:)` makes before a missing message menu fails the test.
    nonisolated static let menuAttempts = 3
    /// How long `waitForLayout` waits before retrying a snapshot that failed (MSGR-11.38-IOS).
    nonisolated static let failedSnapshotPause: TimeInterval = 0.1
    let app: XCUIApplication

    static func open(file: StaticString = #filePath, line: UInt = #line) -> ConversationScrollingScreen {
        let app = XCUIApplication()
        app.launchArguments += [
            "-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "conversation", "-msgr-ui-test-scroll",
        ]
        app.launch()
        let row = app.buttons["chat-row-mara-okafor"]
        XCTAssertTrue(row.waitForExistence(timeout: 10), "Mara's chat row never appeared", file: file, line: line)
        row.tap()
        let screen = ConversationScrollingScreen(app: app)
        XCTAssertTrue(
            screen.body(newest).waitForExistence(timeout: 10),
            "the scroll fixture's newest message never appeared",
            file: file,
            line: line
        )
        return screen
    }

    var list: XCUIElement {
        app.scrollViews["conversation-messages"]
    }

    var composer: XCUIElement {
        app.textViews["conversation-composer"].exists
            ? app.textViews["conversation-composer"] : app.textFields["conversation-composer"]
    }

    func body(_ index: Int) -> XCUIElement {
        app.staticTexts["message-body-scroll-history-\(index)"]
    }

    // MARK: Reading the layout

    /// The layout once two further snapshots agree with the first, to the half point.
    func settled(_ note: String, file: StaticString = #filePath, line: UInt = #line) -> ConversationLayout {
        let deadline = Date().addingTimeInterval(15)
        var previous: ConversationLayout?
        var agreeing = 0
        while Date() < deadline {
            guard let current = snapshotLayout() else { continue }
            if let previous, Self.rounded(previous) == Self.rounded(current) {
                agreeing += 1
                if agreeing >= 2 {
                    let trace = app.descendants(matching: .any).matching(identifier: "conversation-scroll-debug").firstMatch
                    print("SCROLL_TRACE \(note)\n\(trace.exists ? (trace.value as? String ?? "diagnostic value absent") : "diagnostic node absent")")
                    return current
                }
            } else {
                agreeing = 0
            }
            previous = current
        }
        XCTFail(
            "the conversation never settled after \(note): \(previous?.summary ?? "no snapshot")",
            file: file,
            line: line
        )
        return previous ?? ConversationLayout(
            list: .zero, composerBar: .zero, header: .zero, keyboard: nil, window: .zero, visible: [:]
        )
    }

    /// One accessibility snapshot's layout, or nil while the screen's elements are not all there.
    func snapshotLayout() -> ConversationLayout? {
        guard let root = try? app.snapshot() else { return nil }
        var list: CGRect?
        var composerBar: CGRect?
        var header: CGRect?
        var keyboard: CGRect?
        var bodies: [String: CGRect] = [:]
        var stack: [any XCUIElementSnapshot] = [root]
        while let node = stack.popLast() {
            stack.append(contentsOf: node.children)
            switch node.identifier {
            case "conversation-messages" where node.elementType == .scrollView:
                list = node.frame
            case "conversation-composer-bar":
                composerBar = node.frame
            case "conversation-back":
                header = node.frame
            default:
                let prefix = "message-body-"
                if node.identifier.hasPrefix(prefix) {
                    bodies[String(node.identifier.dropFirst(prefix.count))] = node.frame
                }
            }
            // Only an ON-SCREEN keyboard: after a dismissal the simulator can keep the keyboard element in the tree,
            // parked below the window, so `exists` alone does not mean it is up (measured on iOS 17.5).
            if node.elementType == .keyboard, node.frame.height > 0, node.frame.minY < root.frame.maxY - 1 {
                keyboard = node.frame
            }
        }
        guard let list, let composerBar, let header else { return nil }
        let fullyVisible = bodies.filter { _, frame in
            frame.height > 0 && frame.minY >= list.minY - 1 && frame.maxY <= list.maxY + 1
        }
        return ConversationLayout(
            list: list, composerBar: composerBar, header: header, keyboard: keyboard, window: root.frame,
            visible: Self.history(fullyVisible), bodies: fullyVisible,
            newestFrame: bodies["\(Self.historyPrefix)\(Self.newest)"]
        )
    }

    private nonisolated static let historyPrefix = "scroll-history-"

    /// The `scroll-history-<n>` bodies among `bodies`, by n.
    private static func history(_ bodies: [String: CGRect]) -> [Int: CGRect] {
        var visible: [Int: CGRect] = [:]
        for (id, frame) in bodies where id.hasPrefix(historyPrefix) {
            if let index = Int(id.dropFirst(historyPrefix.count)) {
                visible[index] = frame
            }
        }
        return visible
    }

    private static func rounded(_ layout: ConversationLayout) -> [CGFloat] {
        let rects = [layout.list, layout.composerBar, layout.header, layout.keyboard ?? .zero]
            + layout.bodies.keys.sorted().compactMap { layout.bodies[$0] }
        return rects.flatMap { [$0.minX, $0.minY, $0.width, $0.height] }.map { ($0 * 2).rounded() / 2 }
            + [CGFloat(layout.bodies.count)]
    }

    // MARK: Gestures

    /// Opens the keyboard by focusing the composer and waits until the LAYOUT has taken it in. Neither "the keyboard
    /// element exists" (it can linger off screen after a dismissal) nor two equal snapshots (SwiftUI resizes the list
    /// a beat after the keyboard appears) is that signal; both once let a later drag start on the keyboard instead of
    /// the list. The signal is an on-screen keyboard with the composer resting above it.
    func showKeyboard(file: StaticString = #filePath, line: UInt = #line) {
        composer.tap()
        let up = waitForLayout(timeout: 10) { layout in
            guard let keyboard = layout.keyboard else { return false }
            return layout.composerBar.maxY <= keyboard.minY + 1
        }
        if case let .failure(last) = up {
            // A focused composer with no on-screen keyboard is the simulator treating a hardware keyboard as attached
            // (it then never draws the software one); these regressions need the software keyboard, so say so.
            XCTFail(
                "no software keyboard over a resized layout after focusing the composer: \(last). If the composer "
                    + "took focus, the simulator believes a hardware keyboard is attached; boot it fresh or turn off "
                    + "I/O > Keyboard > Connect Hardware Keyboard.",
                file: file,
                line: line
            )
        }
    }

    /// Whether the keyboard has left the screen (an off-window keyboard element counts as gone), within 5 s.
    func waitForKeyboardHidden() -> Bool {
        if case .success = waitForLayout(timeout: 5, until: { $0.keyboard == nil }) {
            return true
        }
        return false
    }

    /// Takes snapshots until `condition` holds or `timeout` passes. Each snapshot is a real accessibility round trip,
    /// so this waits on the screen's own state, never on a fixed sleep. The failure carries the last layout seen.
    /// Shared by the gestures here and by the suites' own waits (MSGR-11.38-IOS), so every caller polls one way.
    func waitForLayout(
        timeout: TimeInterval,
        until condition: (ConversationLayout) -> Bool
    ) -> Result<ConversationLayout, LayoutWaitFailure> {
        let deadline = Date().addingTimeInterval(timeout)
        var last: ConversationLayout?
        while Date() < deadline {
            guard let layout = snapshotLayout() else {
                // A FAILED snapshot can return at once (no app, or the screen's elements not all there yet), so
                // retrying it immediately would spin the CPU the app needs to get there. Only this retry is paced;
                // a successful snapshot is itself a real accessibility round trip and needs none.
                RunLoop.current.run(until: Date().addingTimeInterval(Self.failedSnapshotPause))
                continue
            }
            last = layout
            if condition(layout) {
                return .success(layout)
            }
        }
        return .failure(LayoutWaitFailure(summary: last?.summary ?? "no snapshot"))
    }

    struct LayoutWaitFailure: Error, CustomStringConvertible {
        let summary: String
        var description: String {
            summary
        }
    }

    /// Where a keyboard drag starts: three quarters down the list as `layout` (keyboard up) lays it out, and always on
    /// the list above the composer, never on the keyboard.
    func dragStartY(_ layout: ConversationLayout) -> CGFloat {
        min(layout.list.minY + layout.list.height * 0.75, layout.list.maxY - 20)
    }

    /// An interactive dismissal: a slow drag from `startY` on the list to just above the home indicator, released as
    /// it arrives, so the keyboard has followed the finger almost all the way down. (Ending ON the bottom edge can let
    /// the system's home gesture claim the touch and cancel the dismissal.) The finger scrolls the list as it goes.
    func dismissKeyboardByDragging(from startY: CGFloat, in layout: ConversationLayout) {
        drag(x: layout.list.midX, from: startY, to: layout.window.maxY - 60, hold: 0)
    }

    /// Slow drags from the top part of the list downward (no fling) until the newest message has left the viewport and
    /// the list sits in the middle of the history.
    func scrollIntoHistory(file: StaticString = #filePath, line: UInt = #line) -> ConversationLayout {
        var layout = settled("opening", file: file, line: line)
        for _ in 0 ..< 4 {
            let list = layout.list
            drag(x: list.midX, from: list.minY + list.height * 0.2, to: list.minY + list.height * 0.9, hold: 0.3)
            layout = settled("scrolling into history", file: file, line: line)
        }
        XCTAssertNotNil(
            layout.newestVisible,
            "no history message is visible: \(layout.summary)",
            file: file,
            line: line
        )
        XCTAssertLessThan(
            layout.newestVisible ?? Self.newest,
            Self.newest - 8,
            "the list is not reading older messages: \(layout.summary)",
            file: file,
            line: line
        )
        return layout
    }

    /// A vertical drag between two window points (slow by default), held `hold` seconds before release.
    func drag(
        x: CGFloat,
        from startY: CGFloat,
        to endY: CGFloat,
        hold: TimeInterval,
        velocity: XCUIGestureVelocity = .slow
    ) {
        let origin = app.windows.firstMatch.coordinate(withNormalizedOffset: .zero)
        let start = origin.withOffset(CGVector(dx: x, dy: startY))
        let end = origin.withOffset(CGVector(dx: x, dy: endY))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: velocity, thenHoldForDuration: hold)
    }

    /// Long-presses a history message and picks Reply, so the quote bar appears over the composer.
    ///
    /// The menu's own appearance is the signal. On a starved host the synthesized touch-down and touch-up can reach the
    /// app back to back, so the long press is never recognized and no menu ever comes (measured under ten CPU hogs: the
    /// keyboard and the list untouched, no menu window, 1 press in 3 runs). A press that raised no menu changed
    /// nothing on screen, so it is repeated — at most `menuAttempts` times, each waiting on the menu, and only once the
    /// screen has settled with no menu up — before the absence of Reply fails the test.
    func reply(to index: Int, file: StaticString = #filePath, line: UInt = #line) {
        let reply = app.buttons["message-menu-reply"]
        var attempt = 0
        while attempt < Self.menuAttempts, !reply.exists {
            attempt += 1
            if attempt > 1 {
                let after = settled("an unrecognized long press on message \(index)", file: file, line: line)
                guard !reply.exists else { break }
                // The message must be laid out again before it can be pressed; a list that stays empty is a defect
                // of its own, named here rather than as a missing element.
                guard body(index).waitForExistence(timeout: 10) else {
                    XCTFail(
                        "message \(index) left the list after a long press raised no menu: \(after.summary)",
                        file: file,
                        line: line
                    )
                    return
                }
            }
            body(index).press(forDuration: 1.0)
            _ = reply.waitForExistence(timeout: 5)
        }
        XCTAssertTrue(
            reply.exists,
            "no Reply in the message menu after \(attempt) long press(es)",
            file: file,
            line: line
        )
        reply.tap()
        XCTAssertTrue(
            app.descendants(matching: .any).matching(identifier: "conversation-quote-draft").firstMatch
                .waitForExistence(timeout: 5),
            "the reply bar never appeared",
            file: file,
            line: line
        )
    }

    func cancelReply(file: StaticString = #filePath, line: UInt = #line) {
        app.buttons["conversation-quote-clear"].tap()
        let gone = NSPredicate(format: "exists == false")
        let bar = app.descendants(matching: .any).matching(identifier: "conversation-quote-draft").firstMatch
        XCTAssertEqual(
            XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: gone, object: bar)], timeout: 5),
            .completed,
            "the reply bar never went away",
            file: file,
            line: line
        )
    }
}
