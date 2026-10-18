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
    /// rest 6 pt below the touch-down: within 4 pt of either pan start. A one-segment XCUITest drag can never come
    /// back up, hence `SynthesizedTouch`. `observe` sees the layout while the finger is down.
    func cancelInteractiveDismissal(
        from startY: CGFloat,
        in layout: ConversationLayout,
        whileRunning observe: @escaping (ConversationLayout) -> Void = { _ in }
    ) throws {
        let keyboard = try XCTUnwrap(layout.keyboard, "a cancelled dismissal needs the keyboard up")
        let x = layout.list.midX
        let began = startY + 12
        let rest = startY + 6
        let lowest = keyboard.minY + Self.cancelDip
        try SynthesizedTouch.perform(
            [
                .init(point: CGPoint(x: x, y: startY), time: 0),
                .init(point: CGPoint(x: x, y: began), time: 0.15),
                .init(point: CGPoint(x: x, y: lowest), time: 1.0),
                .init(point: CGPoint(x: x, y: lowest), time: 1.3),
                .init(point: CGPoint(x: x, y: rest + 40), time: 2.1),
                .init(point: CGPoint(x: x, y: rest + 10), time: 2.7),
                .init(point: CGPoint(x: x, y: rest), time: 3.3),
                .init(point: CGPoint(x: x, y: rest), time: 3.8),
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
