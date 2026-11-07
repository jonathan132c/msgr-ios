import XCTest

/// The keyboard-state gestures of `ConversationScrollingScreen` (MSGR-4.12-IOS), kept apart so the screen type stays
/// within the type length limit.
extension ConversationScrollingScreen {
    /// A CANCELLED interactive dismissal: one finger from `startY` on the list slowly down 70 pt into the keyboard
    /// (which follows it down — measured on iOS 17.5: its top went from 561 to 676 pt), held there, then back up to
    /// about where the pan began, slowing to a stop and held there before it lifts — so the keyboard returns instead
    /// of leaving and the finger leaves neither a scroll nor a fling of its own. The list's pan begins some points into
    /// a touch and that slop differs by iOS (about 10 pt measured on iOS 17.5; on iOS 26.2 ending at the 12 pt mark
    /// left 9 pt of the finger's own scroll, so about 3 pt there), so the path starts with a 12 pt slop and comes to
    /// rest 6 pt below the touch-down: within 4 pt of either pan start. The keyboard takes the pan over from the list
    /// (and later hands it back) when the finger is about one composer height above the keyboard's top (measured on
    /// iOS 26.2: 540 pt over a keyboard at 583 pt and a 44 pt composer), and in the frame it does so the list still
    /// takes one more step of the finger's scroll — as long as the finger's step: at the old speed 5–16 pt, more in one
    /// run than another, so the reference ended 0 to 17 pt from its place. The finger therefore crosses that hand-off
    /// band (`band` pt either side) slowly both ways, about half a point per touch step. A one-segment XCUITest drag
    /// can never come back up, hence `SynthesizedTouch`. `observe` sees the layout while the finger is down.
    func cancelInteractiveDismissal(
        from startY: CGFloat,
        in layout: ConversationLayout,
        whileRunning observe: @escaping (ConversationLayout) -> Void = { _ in }
    ) throws {
        let keyboard = try XCTUnwrap(layout.keyboard, "a cancelled dismissal needs the keyboard up")
        let x = layout.list.midX
        let began = startY + 12
        let rest = startY + 6
        let band: CGFloat = 16
        let handOff = keyboard.minY - layout.composerBar.height
        let above = max(began, handOff - band)
        let below = handOff + band
        let lowest = keyboard.minY + 70
        try SynthesizedTouch.perform(
            [
                .init(point: CGPoint(x: x, y: startY), time: 0),
                .init(point: CGPoint(x: x, y: began), time: 0.15),
                .init(point: CGPoint(x: x, y: above), time: 0.8),
                .init(point: CGPoint(x: x, y: below), time: 2.0),
                .init(point: CGPoint(x: x, y: lowest), time: 2.4),
                .init(point: CGPoint(x: x, y: lowest), time: 2.7),
                .init(point: CGPoint(x: x, y: below), time: 3.1),
                .init(point: CGPoint(x: x, y: above), time: 4.3),
                .init(point: CGPoint(x: x, y: min(rest + 10, above)), time: 4.9),
                .init(point: CGPoint(x: x, y: rest), time: 5.5),
                .init(point: CGPoint(x: x, y: rest), time: 6.0),
            ],
            name: "cancelled interactive keyboard dismissal"
        ) {
            if let layout = snapshotLayout() {
                observe(layout)
            }
        }
    }

    /// Brings the keyboard to `shown` (a long press's menu can take it down). Hiding is the interactive dismissal from
    /// `dragStartY`; callers assert the resulting state on the settled layout.
    func setKeyboard(shown: Bool, file: StaticString = #filePath, line: UInt = #line) {
        let note = shown ? "before showing the keyboard" : "before hiding the keyboard"
        let layout = settled(note, file: file, line: line)
        if shown, layout.keyboard == nil {
            showKeyboard(file: file, line: line)
        } else if !shown, layout.keyboard != nil {
            dismissKeyboardByDragging(from: dragStartY(layout), in: layout)
            XCTAssertTrue(waitForKeyboardHidden(), "the dismissal drag left the keyboard up", file: file, line: line)
        }
    }

    /// Fast flings toward the oldest message until a fling no longer moves the list, then slow drags held before
    /// release until one no longer moves it: the top of the conversation, the artboard chat's first messages, with
    /// every history message (the newest included) out of sight. A fling's last few points of deceleration can outlast
    /// the settle check (measured on iOS 26.2: the list still creeping about 1 pt a frame, 112 pt below the top, when
    /// the snapshots agreed); a held drag leaves no momentum, so the list it leaves is the list a test measures.
    func scrollToOldest(file: StaticString = #filePath, line: UInt = #line) -> ConversationLayout {
        var layout = settled("opening", file: file, line: line)
        layout = dragTowardOldest(from: layout, attempts: 30, hold: 0, velocity: .fast, file: file, line: line)
        layout = dragTowardOldest(from: layout, attempts: 3, hold: 0.3, velocity: .slow, file: file, line: line)
        XCTAssertFalse(
            layout.bodies.isEmpty,
            "no message is visible at the top: \(layout.summary)",
            file: file,
            line: line
        )
        XCTAssertNil(layout.visible[Self.newest], "the newest message is still in sight", file: file, line: line)
        return layout
    }

    /// MSGR-21.5-IOS: the "N new messages" pill over the list while reading history.
    var newMessagesPill: XCUIElement {
        app.buttons["conversation-new-messages"]
    }

    /// MSGR-21.5-IOS: slow drags toward the NEWEST message, each held before release so it leaves no fling, until
    /// `reached` holds for the settled layout (at most `attempts` drags); returns that layout. Each drag starts above
    /// the pill, so the finger never lands on it.
    func scrollTowardNewest(
        attempts: Int = 12,
        file: StaticString = #filePath,
        line: UInt = #line,
        until reached: (ConversationLayout) -> Bool
    ) -> ConversationLayout {
        var layout = settled("before scrolling toward the newest message", file: file, line: line)
        for _ in 0 ..< attempts where !reached(layout) {
            let list = layout.list
            drag(x: list.midX, from: list.minY + list.height * 0.7, to: list.minY + list.height * 0.1, hold: 0.3)
            layout = settled("scrolling toward the newest message", file: file, line: line)
        }
        XCTAssertTrue(
            reached(layout),
            "the list never reached the newest message in \(attempts) drags: \(layout.summary)",
            file: file,
            line: line
        )
        return layout
    }

    /// Up to `attempts` drags toward the oldest message, stopping at the first that leaves the visible messages where
    /// they were; returns the last settled layout.
    private func dragTowardOldest(
        from start: ConversationLayout,
        attempts: Int,
        hold: TimeInterval,
        velocity: XCUIGestureVelocity,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> ConversationLayout {
        var layout = start
        for _ in 0 ..< attempts {
            let list = layout.list
            drag(
                x: list.midX, from: list.minY + list.height * 0.15, to: list.minY + list.height * 0.95, hold: hold,
                velocity: velocity
            )
            let next = settled("scrolling to the oldest message", file: file, line: line)
            if next.bodies == layout.bodies {
                break
            }
            layout = next
        }
        return layout
    }
}
