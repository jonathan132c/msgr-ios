import XCTest

/// The geometry assertions of `ConversationScrollingUITests` (MSGR-4.12-IOS), kept apart so the test class stays within
/// the type length limit. Each reads one settled `ConversationLayout`, never whether a scroll was requested.
extension ConversationScrollingUITests {
    @MainActor
    func assertVisible(_ message: XCUIElement, in app: XCUIApplication, note: String) {
        let composer = app.otherElements["conversation-composer-bar"]
        let list = app.scrollViews["conversation-messages"]
        let visible = NSPredicate { _, _ in
            guard message.exists, list.exists, composer.exists else { return false }
            let frame = message.frame
            return frame.height > 0 && frame.minY >= list.frame.minY - 1
                && frame.maxY <= list.frame.maxY + 1 && message.isHittable
                && frame.maxY <= composer.frame.minY + 1
        }
        let result = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: visible, object: nil)], timeout: 8)
        XCTAssertEqual(
            result, .completed,
            "latest message is offscreen after \(note): message=\(message.frame), list=\(list.frame), "
                + "composer=\(composer.exists ? composer.frame : .zero), hittable=\(message.isHittable)"
        )
    }

    func assertNewestAboveComposer(
        _ layout: ConversationLayout,
        _ note: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        assertListClearOfComposer(layout, note, file: file, line: line)
        guard let newest = layout.visible[Self.newest] else {
            return XCTFail(
                "the newest message is not fully visible after \(note): \(layout.summary)",
                file: file,
                line: line
            )
        }
        XCTAssertLessThanOrEqual(
            newest.maxY,
            layout.composerBar.minY + 1,
            "the newest message runs under the composer after \(note): \(layout.summary)",
            file: file,
            line: line
        )
    }

    func assertListClearOfComposer(
        _ layout: ConversationLayout,
        _ note: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertLessThanOrEqual(
            layout.list.maxY,
            layout.composerBar.minY + 1,
            "the list overlaps the composer after \(note): \(layout.summary)",
            file: file,
            line: line
        )
        if let keyboard = layout.keyboard {
            XCTAssertLessThanOrEqual(
                layout.composerBar.maxY,
                keyboard.minY + 1,
                "the composer is under the keyboard after \(note): \(layout.summary)",
                file: file,
                line: line
            )
        }
    }

    /// With the keyboard down the composer rests at the bottom, clear of the home indicator on a Face ID iPhone
    /// (window taller than 700 pt, a 34 pt bottom safe area).
    func assertComposerAboveHomeIndicator(
        _ layout: ConversationLayout,
        _ note: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let clearance: CGFloat = layout.window.height > 700 ? 20 : 0
        XCTAssertLessThanOrEqual(
            layout.composerBar.maxY,
            layout.window.maxY - clearance,
            "the composer sits on the home indicator after \(note): \(layout.summary)",
            file: file,
            line: line
        )
    }

    func assertHeader(
        _ layout: ConversationLayout,
        matches opened: ConversationLayout,
        _ note: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertLessThanOrEqual(
            abs(layout.header.minY - opened.header.minY),
            1,
            "the header moved after \(note): \(layout.header) vs \(opened.header)",
            file: file,
            line: line
        )
    }

    /// The keyboard is on screen (`shown`) or gone, so a leg named "with the keyboard shown / hidden" really was.
    func assertKeyboard(
        _ layout: ConversationLayout,
        shown: Bool,
        _ note: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(
            layout.keyboard != nil,
            shown,
            "the keyboard is \(layout.keyboard == nil ? "hidden" : "shown") at \(note): \(layout.summary)",
            file: file,
            line: line
        )
    }

    func assertNewestHidden(
        _ layout: ConversationLayout,
        _ note: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertNil(
            layout.visible[Self.newest],
            "the list jumped to the newest message after \(note): \(layout.summary)",
            file: file,
            line: line
        )
    }

    func assertHistoryKept(
        from before: ConversationLayout,
        to after: ConversationLayout,
        _ note: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        assertNewestHidden(after, note, file: file, line: line)
        assertListClearOfComposer(after, note, file: file, line: line)
        assertReferenceKept(from: before, to: after, note, file: file, line: line)
    }

    /// The reference is the middle (by position) of the messages fully visible both before and after the transition;
    /// it must keep its pre-transition position in the viewport (from the list's top edge, under the fixed header)
    /// within 8 pt.
    func assertReferenceKept(
        from before: ConversationLayout,
        to after: ConversationLayout,
        _ note: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let common = Set(before.bodies.keys).intersection(after.bodies.keys)
            .sorted { (before.bodies[$0]?.minY ?? 0) < (before.bodies[$1]?.minY ?? 0) }
        guard !common.isEmpty else {
            return XCTFail(
                "no reference message stayed visible through \(note): \(before.summary) -> \(after.summary)",
                file: file,
                line: line
            )
        }
        let reference = common[common.count / 2]
        let moved = (after.offsetFromTop(reference) ?? 0) - (before.offsetFromTop(reference) ?? 0)
        XCTAssertLessThanOrEqual(
            abs(moved),
            Self.tolerance,
            "\(reference) moved \(moved) pt in the viewport through \(note)",
            file: file,
            line: line
        )
    }

    /// While the keyboard followed the finger (every `moving` layout: the viewport resizing under a finger that is on
    /// the keyboard, not on the list) the reference message — the middle of those visible in all of them — kept its
    /// place within 8 pt, and the newest message never came in. This is the cancelled dismissal's resize judged apart
    /// from the finger's own travel: the list stops following the finger once the keyboard takes it, so the finger's
    /// way down to the keyboard and back up is a scroll of its own, and not a symmetric one (measured on iOS 26.2: it
    /// left 5–11 pt between the layouts before and after the gesture while every `moving` layout held the reference
    /// on the same point).
    func assertHistoryHeldWhileTheKeyboardMoved(
        _ moving: [ConversationLayout],
        _ note: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        guard let first = moving.first else {
            return XCTFail(
                "no layout was seen while the keyboard followed the finger in \(note)",
                file: file,
                line: line
            )
        }
        let common = moving.dropFirst().reduce(Set(first.bodies.keys)) { $0.intersection($1.bodies.keys) }
            .sorted { (first.bodies[$0]?.minY ?? 0) < (first.bodies[$1]?.minY ?? 0) }
        guard !common.isEmpty else {
            return XCTFail(
                "no reference message stayed visible while the keyboard followed the finger in \(note): "
                    + moving.map(\.summary).joined(separator: " -> "),
                file: file,
                line: line
            )
        }
        let reference = common[common.count / 2]
        let start = first.offsetFromTop(reference) ?? 0
        let moved = moving.map { ($0.offsetFromTop(reference) ?? 0) - start }.max { abs($0) < abs($1) } ?? 0
        XCTAssertLessThanOrEqual(
            abs(moved),
            Self.tolerance,
            "\(reference) moved \(moved) pt in the viewport while the keyboard followed the finger in \(note)",
            file: file,
            line: line
        )
        if let jumped = moving.first(where: { $0.visible[Self.newest] != nil }) {
            XCTFail(
                "the list jumped to the newest message while the keyboard followed the finger in \(note): "
                    + jumped.summary,
                file: file,
                line: line
            )
        }
    }

    /// Drives a cancelled interactive dismissal from `layout` (keyboard up) and returns the settled layout after it,
    /// failing unless it really was one: while the finger was down the keyboard followed it at least 20 pt down, and
    /// once it lifted the keyboard came back to where it was. `whileTheKeyboardMoves` receives every layout seen with
    /// the keyboard more than 2 pt below where it was.
    @MainActor
    func cancelInteractiveDismissal(
        on screen: ConversationScrollingScreen,
        from layout: ConversationLayout,
        _ note: String,
        whileTheKeyboardMoves track: @escaping (ConversationLayout) -> Void = { _ in },
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws -> ConversationLayout {
        let top = try XCTUnwrap(layout.keyboard?.minY, "no keyboard before \(note)", file: file, line: line)
        var deepest = top
        try screen.cancelInteractiveDismissal(from: screen.dragStartY(layout), in: layout) { now in
            deepest = max(deepest, now.keyboard?.minY ?? deepest)
            if let keyboard = now.keyboard, keyboard.minY > top + 2 {
                track(now)
            }
        }
        let cancelled = screen.settled(note, file: file, line: line)
        XCTAssertGreaterThan(
            deepest - top,
            20,
            "the keyboard never followed the finger down, so \(note) was no interactive dismissal",
            file: file,
            line: line
        )
        XCTAssertEqual(
            cancelled.keyboard?.minY ?? .infinity,
            top,
            accuracy: 1,
            "the keyboard did not come back after \(note): \(cancelled.summary)",
            file: file,
            line: line
        )
        return cancelled
    }

    /// Whether the keyboard left the screen; an element parked below the window counts as gone.
    @MainActor
    func keyboardGone(_ screen: ConversationScrollingScreen) -> Bool {
        screen.waitForKeyboardHidden()
    }
}
