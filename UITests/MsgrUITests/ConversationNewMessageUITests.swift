import XCTest

/// MSGR-4.11-IOS: a NEW last message — sent, or received from the peer — scrolls the conversation to it even while
/// the user reads history, and a message received for another conversation leaves the open one where it was.
/// Driven on the scroll fixture (`-msgr-ui-test-scroll`), whose local messaging stores `/receive <text>` as an
/// incoming message of the open conversation and `/receive-other <text>` as one of the second seeded conversation
/// (`scroll-other`): a UI-test launch has no socket, so a receive is written to the store live delivery writes to.
///
/// Every test types its text FIRST and takes the keyboard down, then scrolls into history (an asserted precondition),
/// and only then taps Send: a tap on Send raises no keyboard, so no keyboard transition can bring the newest message
/// back and make a check pass by accident. Frames come from one accessibility snapshot, never a fixed sleep.
final class ConversationNewMessageUITests: XCTestCase {
    /// A reference message's allowed movement in the viewport (as MSGR-4.12-IOS's history checks).
    private static let tolerance: CGFloat = 8
    private static let bodyPrefix = "message-body-"

    override func setUp() {
        continueAfterFailure = false
    }

    /// AC1: a message sent while reading history becomes the last item, fully visible above the composer.
    @MainActor
    func testSendingWhileReadingHistoryScrollsToTheSentMessage() {
        let text = "Sent while reading history"
        let screen = ConversationScrollingScreen.open()
        prepare(screen, draft: text)
        _ = screen.scrollIntoHistory()

        screen.app.buttons["conversation-send"].tap()

        assertLastAndFullyVisible(screen, label: text, idPrefix: nil, "sending while reading history")
    }

    /// AC2: a message received from the peer while reading history becomes the last item, fully visible above the
    /// composer.
    @MainActor
    func testReceivingWhileReadingHistoryScrollsToTheReceivedMessage() {
        let text = "Received while reading history"
        let screen = ConversationScrollingScreen.open()
        prepare(screen, draft: "/receive \(text)")
        _ = screen.scrollIntoHistory()

        screen.app.buttons["conversation-send"].tap()

        assertLastAndFullyVisible(
            screen, label: text, idPrefix: "scroll-received-", "receiving while reading history"
        )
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
