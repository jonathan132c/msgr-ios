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

    /// A cancelled interactive dismissal while reading history (AC2): the list never jumps to the newest message (the
    /// pre-fix defect, hundreds of points) and stays clear of the composer. On iOS 17 the finger's way down and back up
    /// is symmetric, so the reference also keeps its place within `tolerance` (8 pt). On iOS 26 the finger, the
    /// keyboard following it and the bottom-anchored list resizing under it share one gesture, and how they interleave
    /// depends on when the synthesized events are delivered: the same gesture kept the reference within 8 pt in three
    /// isolated runs and moved it 17 pt in a full-suite run on a loaded host (iOS 26.2), with no scroll from the app
    /// (a reader of history is never followed). There the reference is held to the finger's own dip into the keyboard.
    func assertCancelledDismissalKept(
        from before: ConversationLayout,
        to after: ConversationLayout,
        _ note: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        assertNewestHidden(after, note, file: file, line: line)
        assertListClearOfComposer(after, note, file: file, line: line)
        var tolerance = Self.tolerance
        if #available(iOS 26, *) {
            tolerance = ConversationScrollingScreen.cancelDip
        }
        assertReferenceKept(from: before, to: after, note, tolerance: tolerance, file: file, line: line)
    }

    /// The reference is the middle (by position) of the messages fully visible both before and after the transition;
    /// it must keep its pre-transition position in the viewport (from the list's top edge, under the fixed header)
    /// within `tolerance` (8 pt unless a caller says otherwise).
    func assertReferenceKept(
        from before: ConversationLayout,
        to after: ConversationLayout,
        _ note: String,
        tolerance: CGFloat = ConversationScrollingUITests.tolerance,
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
        let from = before.offsetFromTop(reference) ?? 0
        let to = after.offsetFromTop(reference) ?? 0
        let moved = to - from
        XCTAssertLessThanOrEqual(
            abs(moved),
            tolerance,
            "\(reference) moved \(moved) pt in the viewport through \(note) (\(from) -> \(to) pt below the list's top; "
                + "before: \(before.summary); after: \(after.summary))",
            file: file,
            line: line
        )
    }

    /// Drives a cancelled interactive dismissal from `layout` (keyboard up) and returns the settled layout after it,
    /// failing unless it really was one: while the finger was down the keyboard followed it at least 20 pt down, and
    /// once it lifted the keyboard came back to where it was.
    @MainActor
    func cancelInteractiveDismissal(
        on screen: ConversationScrollingScreen,
        from layout: ConversationLayout,
        _ note: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws -> ConversationLayout {
        let top = try XCTUnwrap(layout.keyboard?.minY, "no keyboard before \(note)", file: file, line: line)
        var deepest = top
        try screen.cancelInteractiveDismissal(from: screen.dragStartY(layout), in: layout) { now in
            deepest = max(deepest, now.keyboard?.minY ?? deepest)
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
