import XCTest

/// MSGR-4.11-IOS: a message the user SENDS scrolls the conversation to it even while reading history, and a message
/// received for another conversation leaves the open one where it was. MSGR-21.5-IOS supersedes the received half: a
/// message RECEIVED while reading history leaves the list where it is and shows the `conversation-new-messages` pill
/// ("1 new message", "2 new messages"), centred above the composer; tapping it scrolls to the newest row, and
/// reaching the bottom by scrolling hides it too. Driven on the scroll fixture (`-msgr-ui-test-scroll`), whose local
/// messaging stores `/receive <text>` as an incoming message of the open conversation and `/receive-other <text>` as
/// one of the second seeded conversation (`scroll-other`): a UI-test launch has no socket, so a receive is written to
/// the store live delivery writes to.
///
/// Every test types its text FIRST and takes the keyboard down, then scrolls into history (an asserted precondition),
/// and only then taps Send: a tap on Send raises no keyboard, so no keyboard transition can move the list and make a
/// check pass by accident. Frames come from one accessibility snapshot, never a fixed sleep.
final class ConversationNewMessageUITests: XCTestCase {
    /// A reference message's allowed movement in the viewport (as MSGR-4.12-IOS's history checks).
    private static let tolerance: CGFloat = 8
    private static let bodyPrefix = "message-body-"
    private static let receivedPrefix = "scroll-received-"

    override func setUp() {
        continueAfterFailure = false
    }

    /// AC1: a message sent while reading history empties the composer at once and becomes the last item, fully visible
    /// above the composer; no pill is shown for it.
    @MainActor
    func testSendingWhileReadingHistoryScrollsToTheSentMessage() {
        let text = "Sent while reading history"
        let screen = ConversationScrollingScreen.open()
        prepare(screen, draft: text)
        _ = screen.scrollIntoHistory()

        screen.app.buttons["conversation-send"].tap()

        let cleared = NSPredicate(format: "NOT (value CONTAINS %@)", text)
        XCTAssertEqual(
            XCTWaiter.wait(
                for: [XCTNSPredicateExpectation(predicate: cleared, object: screen.composer)],
                timeout: UIWait.probe
            ),
            .completed,
            "the composer still holds the sent text: \(String(describing: screen.composer.value))"
        )
        assertLastAndFullyVisible(screen, label: text, idPrefix: nil, "sending while reading history")
        XCTAssertFalse(screen.newMessagesPill.exists, "a sent message showed the new-messages pill")
    }

    /// AC1 (MSGR-21.5-IOS): a message received while reading history keeps the first visible rows where they were and
    /// shows the pill reading "1 new message", then "2 new messages" after a second /receive.
    @MainActor
    func testReceivingWhileReadingHistoryShowsThePillAndKeepsThePlace() {
        let screen = ConversationScrollingScreen.open()
        prepare(screen, draft: "/receive First while reading history")
        let reading = screen.scrollIntoHistory()

        screen.app.buttons["conversation-send"].tap()

        assertPill(screen, reads: "1 new message", "the first message received in history")
        let after = screen.settled("a message received while reading history")
        XCTAssertNil(after.visible[ConversationScrollingScreen.newest], "the list jumped: \(after.summary)")
        XCTAssertFalse(after.bodies.keys.contains { $0.hasPrefix(Self.receivedPrefix) }, "the list jumped")
        assertReferenceKept(from: reading, to: after, "a message received while reading history")

        prepare(screen, draft: "/receive Second while reading history")
        let before = screen.settled("the second draft typed in history")
        screen.app.buttons["conversation-send"].tap()

        assertPill(screen, reads: "2 new messages", "the second message received in history")
        let second = screen.settled("a second message received while reading history")
        XCTAssertFalse(second.bodies.keys.contains { $0.hasPrefix(Self.receivedPrefix) }, "the list jumped")
        assertReferenceKept(from: before, to: second, "a second message received while reading history")
    }

    /// AC1 (MSGR-21.5-IOS): tapping the pill scrolls to the newest row and hides the pill.
    @MainActor
    func testTappingThePillScrollsToTheNewestAndHidesIt() {
        let text = "Received before the tap"
        let screen = ConversationScrollingScreen.open()
        prepare(screen, draft: "/receive \(text)")
        _ = screen.scrollIntoHistory()
        screen.app.buttons["conversation-send"].tap()
        assertPill(screen, reads: "1 new message", "a message received in history")

        screen.newMessagesPill.tap()

        assertLastAndFullyVisible(screen, label: text, idPrefix: Self.receivedPrefix, "tapping the pill")
        assertPillGone(screen, "tapping the pill")
    }

    /// AC1 (MSGR-21.5-IOS): reaching the bottom by scrolling hides the pill and clears its count — the next message
    /// received in history reads "1 new message" again.
    @MainActor
    func testScrollingToTheBottomHidesThePill() {
        let screen = ConversationScrollingScreen.open()
        prepare(screen, draft: "/receive Received before scrolling down")
        _ = screen.scrollIntoHistory()
        screen.app.buttons["conversation-send"].tap()
        assertPill(screen, reads: "1 new message", "a message received in history")

        _ = screen.scrollTowardNewest(until: Self.receivedIsLast)

        assertPillGone(screen, "scrolling to the bottom")
        prepare(screen, draft: "/receive Received after the bottom")
        _ = screen.scrollIntoHistory()
        screen.app.buttons["conversation-send"].tap()
        assertPill(screen, reads: "1 new message", "a message received after the count was cleared")
    }

    /// AC1 (MSGR-21.5-IOS): opening a conversation never shows the pill — neither the first time nor when it is
    /// reopened after a message arrived while reading its history.
    @MainActor
    func testOpeningTheConversationNeverShowsThePill() {
        let screen = ConversationScrollingScreen.open()
        _ = screen.settled("opening the conversation")
        XCTAssertFalse(screen.newMessagesPill.exists, "opening the conversation showed the pill")

        prepare(screen, draft: "/receive Received before leaving")
        _ = screen.scrollIntoHistory()
        screen.app.buttons["conversation-send"].tap()
        assertPill(screen, reads: "1 new message", "a message received in history")
        screen.app.buttons["conversation-back"].tap()
        let row = screen.app.buttons["chat-row-mara-okafor"]
        XCTAssertTrue(row.waitForExistence(timeout: UIWait.standard), "Mara's chat row never came back")
        row.tap()

        if case let .failure(last) = screen.waitForLayout(timeout: UIWait.standard, until: Self.receivedIsLast) {
            XCTFail("reopening did not land at the newest row: \(last)")
        }
        _ = screen.settled("reopening the conversation")
        XCTAssertFalse(screen.newMessagesPill.exists, "reopening the conversation showed the pill")
    }

    /// AC3: a message received for another conversation while reading history keeps the reference message where it
    /// was and the newest message out of sight; the chat list then shows that message, so the write really happened.
    @MainActor
    func testAMessageForAnotherConversationKeepsTheScrollPosition() {
        let text = "Received for the other conversation"
        let screen = ConversationScrollingScreen.open()
        prepare(screen, draft: "/receive-other \(text)")
        let reading = screen.scrollIntoHistory()

        screen.app.buttons["conversation-send"].tap()

        let after = screen.settled("a message for another conversation")
        XCTAssertNil(
            after.visible[ConversationScrollingScreen.newest],
            "the list jumped to the newest message: \(after.summary)"
        )
        assertReferenceKept(from: reading, to: after, "a message for another conversation")
        XCTAssertFalse(
            screen.app.staticTexts.matching(NSPredicate(format: "label == %@", text)).firstMatch.exists,
            "another conversation's message is shown in the open conversation"
        )

        screen.app.buttons["conversation-back"].tap()
        let other = screen.app.buttons["chat-row-scroll-other"]
        let previewed = NSPredicate(format: "value CONTAINS %@", text)
        XCTAssertEqual(
            XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: previewed, object: other)], timeout: 10),
            .completed,
            "the other conversation's row never previewed the received message (row exists: \(other.exists))"
        )
    }

    // MARK: - Helpers

    /// Types `draft` into the composer, takes the keyboard down and waits for the screen to settle.
    @MainActor
    private func prepare(_ screen: ConversationScrollingScreen, draft: String) {
        screen.showKeyboard()
        screen.composer.typeText(draft)
        screen.setKeyboard(shown: false)
        _ = screen.settled("the draft typed, the keyboard down")
    }

    /// Waits (bounded, on accessibility snapshots) until the message labelled `label` is fully visible above the
    /// composer and the lowest fully visible message: the last item. `idPrefix` names the message id it must have.
    @MainActor
    private func assertLastAndFullyVisible(
        _ screen: ConversationScrollingScreen,
        label: String,
        idPrefix: String?,
        _ note: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let message = screen.app.staticTexts.matching(NSPredicate(format: "label == %@", label)).firstMatch
        if !message.waitForExistence(timeout: 10) {
            let layout = screen.settled("a missing \"\(label)\"", file: file, line: line)
            return XCTFail(
                "no message \"\(label)\" after \(note): \(layout.summary), bodies \(layout.bodies.keys.sorted())",
                file: file,
                line: line
            )
        }
        let identifier = message.identifier
        XCTAssertTrue(identifier.hasPrefix(Self.bodyPrefix), "unexpected id \(identifier)", file: file, line: line)
        let id = String(identifier.dropFirst(Self.bodyPrefix.count))
        if let idPrefix {
            XCTAssertTrue(id.hasPrefix(idPrefix), "\(id) is not a \(idPrefix) message", file: file, line: line)
        }
        // The wait catches the scroll arriving; `settled` then confirms it holds at rest. A wait that never sees it
        // fails on its own (MSGR-11.38-IOS), even if the screen settles there later.
        let reached = screen.waitForLayout(timeout: 10) { Self.isLastAndFullyVisible(id, in: $0) }
        let settled = screen.settled(note, file: file, line: line)
        let frame = settled.bodies[id].map { "\($0.integral)" } ?? "not fully visible"
        switch reached {
        case let .success(layout):
            XCTAssertTrue(
                Self.isLastAndFullyVisible(id, in: settled),
                "\(id) did not stay the last fully visible message above the composer after \(note): "
                    + "\(settled.summary), frame \(frame), first seen there \(layout.summary)",
                file: file,
                line: line
            )
        case let .failure(last):
            XCTFail(
                "\(id) never became the last fully visible message above the composer within 10 s of \(note): "
                    + "\(settled.summary), frame \(frame), last seen \(last)",
                file: file,
                line: line
            )
        }
    }

    private static func isLastAndFullyVisible(_ id: String, in layout: ConversationLayout) -> Bool {
        guard let frame = layout.bodies[id] else { return false }
        return frame.maxY <= layout.composerBar.minY + 1
            && layout.list.maxY <= layout.composerBar.minY + 1
            && layout.bodies.values.allSatisfy { $0.maxY <= frame.maxY + 1 }
    }

    /// Whether the newest received message is the last item, fully visible above the composer.
    private static func receivedIsLast(_ layout: ConversationLayout) -> Bool {
        layout.bodies.keys.filter { $0.hasPrefix(receivedPrefix) }.contains { isLastAndFullyVisible($0, in: layout) }
    }

    /// The middle (by position) of the messages fully visible both before and after keeps its place in the viewport,
    /// from the list's top edge, within `tolerance`.
    private func assertReferenceKept(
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
}

/// MSGR-21.5-IOS: the pill's checks, kept apart so the suite stays within the type length limit.
@MainActor
private extension ConversationNewMessageUITests {
    /// Waits (bounded) for the pill to read `label`, then checks it is ONE element (a button labelled with its whole
    /// copy) and MEASURES where it sits: at least 44 pt tall, centred on the list, above the composer.
    func assertPill(
        _ screen: ConversationScrollingScreen,
        reads label: String,
        _ note: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let pill = screen.newMessagesPill
        let reads = NSPredicate(format: "exists == true AND label == %@", label)
        XCTAssertEqual(
            XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: reads, object: pill)], timeout: UIWait.standard),
            .completed,
            "the pill never read \"\(label)\" after \(note) (label: \(pill.exists ? pill.label : "no pill"))",
            file: file,
            line: line
        )
        let layout = screen.settled(note, file: file, line: line)
        let matches = screen.app.descendants(matching: .any).matching(identifier: "conversation-new-messages")
        XCTAssertEqual(matches.count, 1, "the pill is not one accessibility element", file: file, line: line)
        let frame = pill.frame
        XCTAssertGreaterThanOrEqual(frame.height, 44, "the pill \(frame) is under 44 pt", file: file, line: line)
        XCTAssertLessThanOrEqual(
            abs(frame.midX - layout.list.midX),
            2,
            "the pill \(frame) is not centred on the list \(layout.list)",
            file: file,
            line: line
        )
        XCTAssertLessThanOrEqual(
            frame.maxY,
            layout.composerBar.minY + 1,
            "the pill \(frame) is not above the composer \(layout.composerBar)",
            file: file,
            line: line
        )
        XCTAssertGreaterThanOrEqual(frame.minY, layout.list.minY, "the pill left the list", file: file, line: line)
    }

    /// Waits (bounded, on the element's own state) until the pill is gone.
    func assertPillGone(
        _ screen: ConversationScrollingScreen,
        _ note: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let gone = NSPredicate(format: "exists == false")
        XCTAssertEqual(
            XCTWaiter.wait(
                for: [XCTNSPredicateExpectation(predicate: gone, object: screen.newMessagesPill)],
                timeout: UIWait.standard
            ),
            .completed,
            "the pill was still shown after \(note)",
            file: file,
            line: line
        )
    }
}
