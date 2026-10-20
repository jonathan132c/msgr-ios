import XCTest

/// MSGR-4.13-IOS: messages stay drawn and reachable while the real lazy message list relayouts — overscroll at both
/// ends, direction reversals, the typing row, a delivery status, an attachment placeholder, navigating away and back —
/// on the DEBUG mixed-content history (`-msgr-ui-test-scroll mixed`: 84 rows of seven shapes, `ConversationFixture`).
/// Every assertion reads one accessibility snapshot (`RelayoutLayout`) after the screen has SETTLED (consecutive equal
/// snapshots, bounded); in-place changes are driven through the composer (`UITestConversationMessaging.Event`) and
/// waited on by their own on-screen signal, never a fixed sleep.
final class ConversationRelayoutUITests: XCTestCase {
    static let newest = ConversationRelayoutScreen.newest
    static let everyRow = Set(0 ... ConversationRelayoutScreen.newest)
    /// Overscroll / reversal rounds per end.
    static let rounds = 3
    /// Scroll / reversal / bounce cycles around each in-place change.
    static let cycles = 2

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testTypingExpiresThroughTheTimerWithoutAStopEvent() {
        let screen = ConversationRelayoutScreen.open()
        screen.perform(event: "ui-test-event typing")
        let typing = screen.app.descendants(matching: .any).matching(identifier: "conversation-typing").firstMatch
        XCTAssertTrue(typing.waitForExistence(timeout: 10))
        let gone = NSPredicate(format: "exists == false")
        XCTAssertEqual(
            XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: gone, object: typing)], timeout: 20),
            .completed,
            "the production timer must expire without a typing-stop event"
        )
        screen.assertDrawn(screen.settled("after timer expiry"), "after timer expiry")
    }

    /// Focused photo-resize minimization: deliberately omits the original typing/status/fast-scroll cycles.
    @MainActor
    func testAttachmentResizeKeepsEveryRowReachableOnSlowHistorySweeps() {
        var screen = ConversationRelayoutScreen.open()
        let reachFailure = RelayoutReachFailure()
        screen.reachFailure = reachFailure
        let app = screen.app
        addTeardownBlock { @MainActor in reachFailure.captureAfterFailure(app) }
        var seen = Set<Int>()
        changeAttachmentHeight(screen, seen: &seen)
        seen.removeAll()
        screen.assertDrawn(screen.reach(0, seen: &seen, velocity: .slow), "first after photo resize")
        screen.assertDrawn(screen.reach(Self.newest, seen: &seen, velocity: .slow), "last after photo resize")
        XCTAssertEqual(Self.everyRow.subtracting(seen).sorted(), [], "retained mixed rows missing after resize sweeps")
    }

    /// AC1: repeated overscroll of each end and direction reversals; once motion settles an expected message is
    /// visible, no blank stretch remains, and both the first and the last mixed message are still reachable.
    @MainActor
    func testRepeatedOverscrollAtBothEndsAndReversalsLeaveMessagesDrawnAndReachable() {
        let screen = ConversationRelayoutScreen.open()
        var seen = Set<Int>()
        let opened = screen.settled("opening")
        screen.assertDrawn(opened, "opening")
        XCTAssertTrue(opened.visibleMixed.contains(Self.newest), "the newest is not on screen: \(opened.summary)")

        for round in 1 ... Self.rounds {
            screen.reach(0, seen: &seen)
            screen.bounce(atTop: true)
            screen.bounce(atTop: true)
            screen.reverse()
            screen.bounce(atTop: true)
            let top = screen.settled("top overscroll round \(round)")
            screen.assertDrawn(top, "top overscroll round \(round)")
            XCTAssertFalse(top.mixedIndices.isEmpty, "no mixed message after top round \(round): \(top.summary)")

            screen.reach(Self.newest, seen: &seen)
            screen.bounce(atTop: false)
            screen.bounce(atTop: false)
            screen.reverse()
            screen.bounce(atTop: false)
            let bottom = screen.settled("bottom overscroll round \(round)")
            screen.assertDrawn(bottom, "bottom overscroll round \(round)")
            XCTAssertFalse(bottom.mixedIndices.isEmpty, "no mixed message after bottom round \(round)")
        }

        seen.removeAll()
        screen.assertDrawn(screen.reach(0, seen: &seen, velocity: .slow), "reaching the first mixed message")
        seen.removeAll()
        screen.assertDrawn(screen.reach(Self.newest, seen: &seen, velocity: .slow), "reaching the last mixed message")
        XCTAssertEqual(
            Self.everyRow.subtracting(seen).sorted(),
            [],
            "mixed messages never drawn on a slow sweep from the first to the last"
        )
    }

    /// AC2: the scroll sequence repeated while the typing row appears and expires, the pending outgoing row turns Sent
    /// and the image placeholders become photos; afterwards every mixed row is reached again, none
    /// drawn twice, no blank stretch.
    @MainActor
    func testTypingStatusAndAttachmentChangesDuringScrollingKeepEveryRowReachableOnce() {
        var screen = ConversationRelayoutScreen.open()
        let reachFailure = RelayoutReachFailure()
        screen.reachFailure = reachFailure
        let app = screen.app
        addTeardownBlock { @MainActor in reachFailure.captureAfterFailure(app) }
        var seen = Set<Int>()

        // The typing row sits under the newest message, so it is read there (a lazy list builds nothing far away).
        screen.perform(event: "ui-test-event typing")
        screen.reach(Self.newest, seen: &seen)
        let typing = app.descendants(matching: .any).matching(identifier: "conversation-typing").firstMatch
        XCTAssertTrue(typing.waitForExistence(timeout: 10), "the typing row never appeared")
        scrollCycles(screen, Self.cycles, "with the typing row up", seen: &seen)
        screen.reach(Self.newest, seen: &seen)
        XCTAssertTrue(
            screen.scrolling.app.staticTexts["message-body-mixed-history-\(Self.newest)"].exists,
            "the newest message is not built, so the typing row's absence would prove nothing"
        )
        let gone = NSPredicate(format: "exists == false")
        XCTAssertEqual(
            XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: gone, object: typing)], timeout: 20),
            .completed,
            "the typing row never went away"
        )
        scrollCycles(screen, Self.cycles, "after the typing row went", seen: &seen)

        screen.perform(event: "ui-test-event status")
        let status = app.staticTexts["message-status-mixed-history-\(Self.newest)"]
        let sent = NSPredicate(format: "label ENDSWITH %@", "Sent")
        XCTAssertEqual(
            XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: sent, object: status)], timeout: 10),
            .completed,
            "the pending row never turned Sent"
        )
        scrollCycles(screen, Self.cycles, "after the status change", seen: &seen)

        changeAttachmentHeight(screen, seen: &seen)
        scrollCycles(screen, Self.cycles, "after the attachment change", seen: &seen)

        seen.removeAll()
        screen.assertDrawn(screen.reach(0, seen: &seen, velocity: .slow), "the first message after the updates")
        seen.removeAll()
        screen.assertDrawn(screen.reach(Self.newest, seen: &seen, velocity: .slow), "the last after the updates")
        XCTAssertEqual(
            Self.everyRow.subtracting(seen).sorted(),
            [],
            "mixed messages missing after the typing, status and attachment updates"
        )
    }

    /// AC3: leaving the conversation and coming back — after scrolling into the history, and after an interactive
    /// keyboard dismissal — shows messages without relaunching the app, at a settled position with no blank stretch
    /// from which both ends are still reachable.
    @MainActor
    func testNavigatingAwayAndBackAfterScrollingAndAKeyboardDismissalShowsMessages() {
        let screen = ConversationRelayoutScreen.open()
        var seen = Set<Int>()

        screen.reach(40, seen: &seen)
        screen.reverse()
        screen.assertDrawn(screen.settled("scrolling into the history"), "scrolling into the history")
        screen.leaveConversation()
        screen.enterConversation()
        let returned = screen.settled("returning after scrolling")
        screen.assertDrawn(returned, "returning after scrolling")
        XCTAssertFalse(returned.mixedIndices.isEmpty, "no mixed message after returning: \(returned.summary)")

        screen.reach(30, seen: &seen, velocity: .slow)
        screen.scrolling.showKeyboard()
        let shown = screen.scrolling.settled("the keyboard in history")
        screen.scrolling.dismissKeyboardByDragging(from: screen.scrolling.dragStartY(shown), in: shown)
        XCTAssertTrue(screen.scrolling.waitForKeyboardHidden(), "the dismissal drag left the keyboard up")
        screen.assertDrawn(screen.settled("an interactive keyboard dismissal"), "an interactive keyboard dismissal")
        screen.leaveConversation()
        screen.enterConversation()
        let back = screen.settled("returning after a keyboard dismissal")
        screen.assertDrawn(back, "returning after a keyboard dismissal")
        XCTAssertFalse(back.mixedIndices.isEmpty, "no mixed message after returning: \(back.summary)")

        screen.reach(0, seen: &seen)
        screen.reach(Self.newest, seen: &seen)
    }

    @MainActor
    private func changeAttachmentHeight(_ screen: ConversationRelayoutScreen, seen: inout Set<Int>) {
        let app = screen.app
        screen.reach(ConversationRelayoutScreen.newestPlaceholder, seen: &seen)
        let caption = app.staticTexts.matching(
            NSPredicate(
                format: "label BEGINSWITH %@",
                "Mixed history \(ConversationRelayoutScreen.newestPlaceholder) ·"
            )
        ).firstMatch
        XCTAssertTrue(caption.exists)
        let messageID = String(caption.identifier.dropFirst("message-body-".count))
        let bubble = app.descendants(matching: .any).matching(identifier: "message-bubble-\(messageID)").firstMatch
        let beforeHeight = bubble.frame.height
        XCTAssertGreaterThan(beforeHeight, 0)
        screen.perform(event: "ui-test-event attachment")
        screen.reach(ConversationRelayoutScreen.newestPlaceholder, seen: &seen)
        let photo = bubble.descendants(matching: .any).matching(identifier: "attachment-photo").firstMatch
        let resized = NSPredicate { _, _ in
            bubble.exists && bubble.frame.height > 0 && photo.exists
                && abs(bubble.frame.height - beforeHeight) > 10
        }
        XCTAssertEqual(
            XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: resized, object: bubble)], timeout: 10),
            .completed,
            "the same attachment row did not change height after its photo loaded"
        )
    }

    /// `count` rounds of: a fling into the history, quick reversals, back to the newest message and an overscroll of
    /// the bottom — each settled round asserted drawn.
    @MainActor
    private func scrollCycles(
        _ screen: ConversationRelayoutScreen,
        _ count: Int,
        _ note: String,
        seen: inout Set<Int>,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        for cycle in 1 ... count {
            screen.drag(from: 0.2, to: 0.9, velocity: .fast)
            screen.reverse()
            let scrolled = "cycle \(cycle) \(note)"
            screen.assertDrawn(screen.settled(scrolled, file: file, line: line), scrolled, file: file, line: line)
            screen.reach(Self.newest, seen: &seen, file: file, line: line)
            screen.bounce(atTop: false)
            let bounced = "bounce \(cycle) \(note)"
            screen.assertDrawn(screen.settled(bounced, file: file, line: line), bounced, file: file, line: line)
        }
    }
}
