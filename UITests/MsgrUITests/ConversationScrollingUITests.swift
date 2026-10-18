import XCTest

/// Conversation scrolling through the real SwiftUI screen on the DEBUG scroll fixture (`-msgr-ui-test-scroll`: 84
/// mixed-height history messages after the artboard chat, local storage-backed sends). MSGR-4.11-IOS's sends and
/// reopening, then MSGR-4.12-IOS's keyboard and composer resizes. Every assertion reads frames from one accessibility
/// snapshot (`ConversationLayout`) after the screen has settled — never whether a scroll was requested.
final class ConversationScrollingUITests: XCTestCase {
    /// AC2's tolerance for a reference message's viewport-relative position.
    static let tolerance: CGFloat = 8
    static let newest = ConversationScrollingScreen.newest
    /// About one wrapped line of draft text (the field is about 250 pt wide at 15 pt): six of them pass the field's
    /// 1…5-line limit. Return does not add a line in the vertical field (measured), so the draft grows by wrapping.
    private static let draftPhrase = "Wrapping words fill this composer line again. "
    private static let deletePhrase = String(repeating: XCUIKeyboardKey.delete.rawValue, count: draftPhrase.count)
    private static let draftSteps = 6
    /// One ~20 pt line of 15 pt text sits inside the composer's 44 pt minimum, so five lines (~98 pt, measured on
    /// iOS 17.5) are at least this much taller than one.
    private static let fourLinesOfGrowth: CGFloat = 45

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testOpeningAndRepeatedSendsKeepLatestMessageAboveComposer() {
        let app = XCUIApplication()
        app.launchArguments += [
            "-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "conversation", "-msgr-ui-test-scroll",
        ]
        app.launch()
        let row = app.buttons["chat-row-mara-okafor"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        let history = app.staticTexts["message-body-scroll-history-\(Self.newest)"]
        assertVisible(history, in: app, note: "opening a long conversation")
        let composer = app.textViews["conversation-composer"].exists
            ? app.textViews["conversation-composer"] : app.textFields["conversation-composer"]
        composer.tap()
        XCTAssertTrue(
            app.keyboards.firstMatch.waitForExistence(timeout: 5),
            "the scrolling regression must exercise the software keyboard"
        )
        assertVisible(history, in: app, note: "opening the keyboard")
        for index in 0 ..< 3 {
            let text = "Scroll sent \(index)"
            composer.typeText(text)
            app.buttons["conversation-send"].tap()
            let message = app.staticTexts.matching(NSPredicate(format: "label == %@", text)).firstMatch
            assertVisible(message, in: app, note: "send \(index + 1)")
        }
        app.buttons["conversation-back"].tap()
        row.tap()
        let last = app.staticTexts.matching(NSPredicate(format: "label == %@", "Scroll sent 2")).firstMatch
        assertVisible(last, in: app, note: "reopening the conversation")
    }

    // MARK: - MSGR-4.12-IOS

    /// AC1: at the newest message, three keyboard show / interactive-dismissal cycles each leave the last bubble fully
    /// above the composer, the composer above the keyboard (or the home indicator) and the header where it was.
    @MainActor
    func testRepeatedKeyboardShowAndHideAtTheNewestMessageKeepsTheLastBubbleAboveTheComposer() {
        let screen = ConversationScrollingScreen.open()
        let opened = screen.settled("opening")
        assertNewestAboveComposer(opened, "opening")
        for cycle in 1 ... 3 {
            screen.showKeyboard()
            let shown = screen.settled("keyboard show \(cycle)")
            assertNewestAboveComposer(shown, "keyboard show \(cycle)")
            XCTAssertNotNil(shown.keyboard, "no keyboard frame after show \(cycle)")
            assertHeader(shown, matches: opened, "keyboard show \(cycle)")

            screen.dismissKeyboardByDragging(from: screen.dragStartY(shown), in: shown)
            XCTAssertTrue(keyboardGone(screen), "the dismissal drag left the keyboard up (cycle \(cycle))")
            let hidden = screen.settled("keyboard hide \(cycle)")
            assertNewestAboveComposer(hidden, "keyboard hide \(cycle)")
            assertComposerAboveHomeIndicator(hidden, "keyboard hide \(cycle)")
            assertHeader(hidden, matches: opened, "keyboard hide \(cycle)")
        }
    }

    /// AC2 / AC4's regression (pre-fix red: every viewport height change scrolled to the newest message) in the middle
    /// of the history: opening the keyboard, a CANCELLED interactive dismissal (the finger goes down into the keyboard
    /// and back up, so the keyboard returns) and a full interactive dismissal. Opening the keyboard must keep the
    /// reference message within 8 pt of its pre-transition place in the viewport; so must the cancelled dismissal —
    /// on iOS 26 for as long as the keyboard follows the finger (the resize), since there the finger's own way to the
    /// keyboard and back scrolls the list unevenly (`assertHistoryHeldWhileTheKeyboardMoved`); no transition may bring
    /// the newest message in. A full dismissal's finger scrolls the list by its own travel here, so its 8 pt check is
    /// made where that scroll is spent against the top edge:
    /// `testKeyboardTransitionsAtTheOldestMessagesKeepTheReferenceMessage`.
    @MainActor
    func testKeyboardTransitionsWhileReadingHistoryKeepTheReferenceMessage() throws {
        let screen = ConversationScrollingScreen.open()
        let reading = screen.scrollIntoHistory()

        screen.showKeyboard()
        let shown = screen.settled("opening the keyboard in history")
        assertHistoryKept(from: reading, to: shown, "opening the keyboard in history")
        XCTAssertNotNil(shown.keyboard, "no keyboard frame after opening it")

        var moving: [ConversationLayout] = []
        let cancelled = try cancelInteractiveDismissal(
            on: screen, from: shown, "a cancelled dismissal in history", whileTheKeyboardMoves: { moving.append($0) }
        )
        if #available(iOS 26, *) {
            // iOS 26 stops the list following the finger once the keyboard takes it, so the finger's way down to the
            // keyboard and back up is a scroll of its own and not a symmetric one (measured on iOS 26.2: 10.7 pt
            // between the layouts before and after the gesture, with no scroll from the app). The 8 pt check is made
            // over the layouts taken while the keyboard followed the finger — the resize itself.
            assertHistoryHeldWhileTheKeyboardMoved(moving, "a cancelled interactive dismissal in history")
            assertNewestHidden(cancelled, "a cancelled interactive dismissal in history")
            assertListClearOfComposer(cancelled, "a cancelled interactive dismissal in history")
        } else {
            // Before iOS 26 the list keeps following the finger while the keyboard does, so a layout taken mid-gesture
            // carries the finger's travel; the finger's way back is symmetric, so the direct comparison holds.
            assertHistoryKept(from: shown, to: cancelled, "a cancelled interactive dismissal in history")
        }

        screen.dismissKeyboardByDragging(from: screen.dragStartY(cancelled), in: cancelled)
        XCTAssertTrue(keyboardGone(screen), "the dismissal drag left the keyboard up")
        let dismissed = screen.settled("a full interactive dismissal in history")
        assertNewestHidden(dismissed, "a full interactive dismissal in history")
        assertListClearOfComposer(dismissed, "a full interactive dismissal in history")
    }

    /// AC2 at the oldest messages (reading history, the newest far out of sight): opening the keyboard, a full
    /// interactive dismissal, opening it again and a cancelled interactive dismissal each keep the reference message
    /// within 8 pt of its pre-transition place in the viewport. At the top edge the dismissal drag only stretches the
    /// list, which springs back, so the finger leaves no scroll of its own and the comparison is direct — except for
    /// the cancelled dismissal on iOS 26 (see there).
    @MainActor
    func testKeyboardTransitionsAtTheOldestMessagesKeepTheReferenceMessage() throws {
        let screen = ConversationScrollingScreen.open()
        let top = screen.scrollToOldest()

        screen.showKeyboard()
        let shown = screen.settled("opening the keyboard at the oldest messages")
        assertHistoryKept(from: top, to: shown, "opening the keyboard at the oldest messages")

        screen.dismissKeyboardByDragging(from: screen.dragStartY(shown), in: shown)
        XCTAssertTrue(keyboardGone(screen), "the dismissal drag left the keyboard up")
        let dismissed = screen.settled("a full interactive dismissal at the oldest messages")
        assertHistoryKept(from: shown, to: dismissed, "a full interactive dismissal at the oldest messages")

        screen.showKeyboard()
        let reopened = screen.settled("reopening the keyboard at the oldest messages")
        assertHistoryKept(from: dismissed, to: reopened, "reopening the keyboard at the oldest messages")

        let cancelled = try cancelInteractiveDismissal(on: screen, from: reopened, "a cancelled dismissal at the top")
        if #available(iOS 26, *) {
            // iOS 26 does not stretch the list past its top while the keyboard follows the finger, so the finger's
            // way back up scrolls it by its own travel (measured on iOS 26.2: the offset only rose, 16 to 171 pt,
            // with no scroll from the app). The 8 pt check of a cancelled dismissal is made in history, over the
            // layouts taken while the keyboard follows the finger; here the list must still keep the newest message
            // out and clear the bar.
            assertNewestHidden(cancelled, "a cancelled interactive dismissal at the oldest messages")
            assertListClearOfComposer(cancelled, "a cancelled interactive dismissal at the oldest messages")
        } else {
            assertHistoryKept(from: reopened, to: cancelled, "a cancelled interactive dismissal at the oldest messages")
        }
    }

    /// AC3 at the newest message: a draft grown from one to five lines and shrunk back, and a reply added and
    /// cancelled, with the keyboard shown and hidden, never put the list under the composer and keep the last bubble
    /// visible.
    @MainActor
    func testDraftGrowthAndARepliesAtTheNewestMessageKeepTheLastBubbleVisible() {
        let screen = ConversationScrollingScreen.open()
        screen.showKeyboard()
        var layout = screen.settled("keyboard show")
        let oneLine = layout.composerBar.height
        var heights = [oneLine]
        for step in 1 ... Self.draftSteps {
            screen.composer.typeText(Self.draftPhrase)
            layout = screen.settled("draft step \(step)")
            assertNewestAboveComposer(layout, "draft step \(step)")
            XCTAssertGreaterThanOrEqual(layout.composerBar.height, heights[heights.count - 1] - 1, "step \(step)")
            heights.append(layout.composerBar.height)
        }
        XCTAssertGreaterThanOrEqual(
            heights[heights.count - 1] - oneLine,
            Self.fourLinesOfGrowth,
            "the draft never grew to five lines: \(heights)"
        )
        for step in (0 ..< Self.draftSteps).reversed() {
            screen.composer.typeText(Self.deletePhrase)
            layout = screen.settled("draft shrink to step \(step)")
            assertNewestAboveComposer(layout, "draft shrink to step \(step)")
            XCTAssertLessThanOrEqual(layout.composerBar.height, heights[step + 1] + 1, "shrink step \(step)")
        }
        XCTAssertLessThanOrEqual(abs(layout.composerBar.height - oneLine), 1, "the emptied draft is not one line")

        // Every reply leg is measured in the keyboard state it names (a long press's menu can take the keyboard
        // down, so the state is restored and then asserted before the layout is judged).
        for shown in [true, false] {
            let state = shown ? "shown" : "hidden"
            screen.setKeyboard(shown: shown)
            layout = screen.settled("keyboard \(state) before a reply")
            assertKeyboard(layout, shown: shown, "before a reply")
            assertNewestAboveComposer(layout, "keyboard \(state) before a reply")

            screen.reply(to: Self.newest)
            screen.setKeyboard(shown: shown)
            layout = screen.settled("a reply with the keyboard \(state)")
            assertKeyboard(layout, shown: shown, "a reply")
            assertNewestAboveComposer(layout, "a reply with the keyboard \(state)")

            screen.cancelReply()
            layout = screen.settled("cancelling the reply with the keyboard \(state)")
            assertKeyboard(layout, shown: shown, "cancelling the reply")
            assertNewestAboveComposer(layout, "cancelling the reply with the keyboard \(state)")
        }
    }

    /// AC3 while reading history: a reply bar and a growing / shrinking draft keep the visible reference message
    /// within 8 pt and never bring the newest message in.
    @MainActor
    func testDraftGrowthAndARepliesWhileReadingHistoryKeepTheReferenceMessage() throws {
        let screen = ConversationScrollingScreen.open()
        var before = screen.scrollIntoHistory()
        let target = try XCTUnwrap(before.visible.keys.max(), "no history message to reply to")
        assertKeyboard(before, shown: false, "before a reply in history")

        screen.reply(to: target)
        var after = screen.settled("a reply in history, keyboard hidden")
        assertKeyboard(after, shown: false, "a reply in history")
        assertHistoryKept(from: before, to: after, "a reply in history, keyboard hidden")
        before = after
        screen.cancelReply()
        after = screen.settled("cancelling the reply in history, keyboard hidden")
        assertKeyboard(after, shown: false, "cancelling the reply in history")
        assertHistoryKept(from: before, to: after, "cancelling the reply in history, keyboard hidden")

        before = after
        screen.showKeyboard()
        after = screen.settled("the keyboard in history")
        assertHistoryKept(from: before, to: after, "the keyboard in history")
        let oneLine = after.composerBar.height
        for step in 1 ... Self.draftSteps {
            before = after
            screen.composer.typeText(Self.draftPhrase)
            after = screen.settled("draft step \(step) in history")
            assertHistoryKept(from: before, to: after, "draft step \(step) in history")
        }
        XCTAssertGreaterThanOrEqual(
            after.composerBar.height - oneLine,
            Self.fourLinesOfGrowth,
            "the draft never grew to five lines in history"
        )
        for step in (0 ..< Self.draftSteps).reversed() {
            before = after
            screen.composer.typeText(Self.deletePhrase)
            after = screen.settled("draft shrink to step \(step) in history")
            assertHistoryKept(from: before, to: after, "draft shrink to step \(step) in history")
        }

        // With the keyboard shown (restored if the long press's menu took it down, then asserted).
        screen.setKeyboard(shown: true)
        before = screen.settled("the keyboard in history before a reply")
        assertKeyboard(before, shown: true, "before a reply in history")
        try screen.reply(to: XCTUnwrap(before.visible.keys.max(), "no history message to reply to"))
        screen.setKeyboard(shown: true)
        after = screen.settled("a reply in history, keyboard shown")
        assertKeyboard(after, shown: true, "a reply in history")
        assertHistoryKept(from: before, to: after, "a reply in history, keyboard shown")
        before = after
        screen.cancelReply()
        after = screen.settled("cancelling the reply in history, keyboard shown")
        assertKeyboard(after, shown: true, "cancelling the reply in history")
        assertHistoryKept(from: before, to: after, "cancelling the reply in history, keyboard shown")
    }
}
