import XCTest

/// MSGR-21.2-IOS: the send / receive motion (design/msgr/MessageMotion.dc.html) on the real conversation screen,
/// driven on the scroll fixture (`-msgr-ui-test-scroll`: `/receive <text>` stores an incoming message) and, for the
/// typing case, the mixed history (`ui-test-event typing`). Bounded waits observe composer, pill, typing and stable
/// visible-bubble states. MessageMotionTests and ConversationModelMotionTests measure the 500 ms bound on elapsed
/// motion time; XCUITest action and accessibility-snapshot latency are outside that duration.
///
/// Honest scope: these hold on the pre-motion screen too (a bubble with no motion is at rest at once), so they
/// guard the invariants the motion must keep — the entrance's timing is pinned by MessageMotionTests and
/// MessageEntrancePlanTests. MSGR-4.12/4.13-IOS's scroll suites and the new-messages pill suite run unchanged beside
/// it.
final class ConversationMessageMotionUITests: XCTestCase {
    /// The pill suite's tolerance for a reference row kept in place while reading history (MSGR-4.12-IOS).
    private static let keptTolerance: CGFloat = 8
    private static let bodyPrefix = "message-body-"

    override func setUp() {
        continueAfterFailure = false
    }

    // MARK: AC2 — at the bottom

    @MainActor
    func testASendAtBottomEmptiesTheComposerAndSettles() {
        let text = "Motion sent at the bottom"
        let screen = ConversationScrollingScreen.open()
        prepare(screen, draft: text)

        screen.app.buttons["conversation-send"].tap()

        assertComposerCleared(screen, of: text)
        assertSettled(screen.app, body: text, "a message sent at the bottom")
        XCTAssertFalse(screen.newMessagesPill.exists, "a send at the bottom showed the pill")
    }

    @MainActor
    func testAReceiveAtBottomSettlesWithoutAPill() {
        let text = "Motion received at the bottom"
        let screen = ConversationScrollingScreen.open()
        prepare(screen, draft: "/receive \(text)")

        screen.app.buttons["conversation-send"].tap()

        assertSettled(screen.app, body: text, "a message received at the bottom")
        XCTAssertFalse(screen.newMessagesPill.exists, "a message received at the bottom showed the pill")
    }

    // MARK: AC2 — reading history

    @MainActor
    func testAMessageReceivedInHistoryKeepsTheFirstVisibleRowAndShowsThePill() throws {
        let screen = ConversationScrollingScreen.open()
        prepare(screen, draft: "/receive Motion received in history")
        let reading = screen.scrollIntoHistory()
        let first = try XCTUnwrap(Self.firstVisible(reading), "no visible row while reading history")

        screen.app.buttons["conversation-send"].tap()

        let pill = NSPredicate(format: "exists == true AND label == %@", "1 new message")
        XCTAssertEqual(
            XCTWaiter.wait(
                for: [XCTNSPredicateExpectation(predicate: pill, object: screen.newMessagesPill)],
                timeout: UIWait.standard
            ),
            .completed,
            "conversation-new-messages never read \"1 new message\""
        )
        let after = screen.settled("a message received while reading history")
        XCTAssertEqual(Self.firstVisible(after), first, "the first visible row changed: \(after.summary)")
        let moved = (after.offsetFromTop(first) ?? .infinity) - (reading.offsetFromTop(first) ?? 0)
        XCTAssertLessThanOrEqual(abs(moved), Self.keptTolerance, "the first visible row \(first) moved \(moved) pt")
        let beforeFrame = try XCTUnwrap(reading.bodies[first])
        let afterFrame = try XCTUnwrap(after.bodies[first])
        XCTAssertEqual(afterFrame.minX, beforeFrame.minX, accuracy: 0.5, "the first visible row moved horizontally")
        XCTAssertEqual(afterFrame.width, beforeFrame.width, accuracy: 0.5, "the first visible row changed width")
        XCTAssertEqual(afterFrame.height, beforeFrame.height, accuracy: 0.5, "the first visible row changed height")
    }

    @MainActor
    func testASendFromHistoryScrollsToItAndSettles() {
        let text = "Motion sent from history"
        let screen = ConversationScrollingScreen.open()
        prepare(screen, draft: text)
        _ = screen.scrollIntoHistory()

        screen.app.buttons["conversation-send"].tap()

        assertComposerCleared(screen, of: text)
        let id = assertSettled(screen.app, body: text, "a message sent from history")
        let layout = screen.settled("the send from history at rest")
        let frame = id.flatMap { layout.bodies[$0] }
        XCTAssertNotNil(frame, "the sent message is not fully visible: \(layout.summary)")
        if let frame {
            XCTAssertLessThanOrEqual(frame.maxY, layout.composerBar.minY + 1, "the sent message is under the composer")
            XCTAssertTrue(layout.bodies.values.allSatisfy { $0.maxY <= frame.maxY + 1 }, "it is not the last item")
        }
    }

    // MARK: AC4 — the typing row goes first

    @MainActor
    func testAReceiveWhileTypingRemovesTheTypingRowAndSettles() {
        let text = "Motion received after typing"
        let screen = ConversationRelayoutScreen.open()
        screen.perform(event: "ui-test-event typing")
        var seen = Set<Int>()
        screen.reach(ConversationRelayoutScreen.newest, seen: &seen)
        let typing = screen.app.descendants(matching: .any).matching(identifier: "conversation-typing").firstMatch
        XCTAssertTrue(typing.waitForExistence(timeout: UIWait.probe), "the typing row never appeared")

        screen.send(event: "/receive \(text)")

        // Wait on the receive's own signal first: the bubble at rest. Its entrance starts only after the typing row's
        // 140 ms fade and the fading copy is hidden from accessibility, so once the bubble has settled the typing row
        // must already be gone. Polling the row's absence on a short timer instead raced the accessibility query
        // itself (one snapshot of the busy, animating screen took over 4 s under a three-clone gate run).
        assertSettled(screen.app, body: text, "a message received while the peer typed")
        XCTAssertFalse(typing.exists, "the typing row stayed after the message arrived")
    }

    // MARK: AC5 — Reduce Motion

    @MainActor
    func testUnderReduceMotionSendAndReceiveSettleWithNormalAccessibility() {
        let screen = Self.openScrollFixture(extraArguments: ["-msgr-ui-test-reduce-motion"])
        let sent = "Sent with accessibility enabled"
        prepare(screen, draft: sent)
        screen.app.buttons["conversation-send"].tap()
        assertComposerCleared(screen, of: sent)
        let sentID = assertSettled(screen.app, body: sent, "a send under Reduce Motion")

        let received = "Received with accessibility enabled"
        prepare(screen, draft: "/receive \(received)")
        screen.app.buttons["conversation-send"].tap()
        let receivedID = assertSettled(screen.app, body: received, "a receive under Reduce Motion")

        for (id, text) in [(sentID, sent), (receivedID, received)] {
            guard let id else { continue }
            let bubbles = screen.app.descendants(matching: .any).matching(identifier: "message-bubble-\(id)")
            XCTAssertEqual(bubbles.count, 1, "row \(id) is not one accessibility element")
            let bubble = bubbles.firstMatch
            let value = bubble.value as? String ?? ""
            XCTAssertEqual(value, "", "row \(id) reports a value (\(value)) under Reduce Motion")
            let bodies = screen.app.staticTexts.matching(identifier: "message-body-\(id)")
            XCTAssertEqual(bodies.count, 1, "the message body has duplicate accessibility elements")
            XCTAssertEqual(bodies.firstMatch.label, text, "the message label changed under Reduce Motion")
            XCTAssertEqual(bodies.firstMatch.value as? String ?? "", "", "the message gained a motion value")
            for word in ["motion", "animat", "moving", "entrance", "settling", "at rest"] {
                XCTAssertFalse(bubble.label.lowercased().contains(word), "row \(id) announces motion: \(bubble.label)")
                XCTAssertFalse(value.lowercased().contains(word), "row \(id) reports motion: \(value)")
            }
        }
        // Label/value checks do not prove the absence of an accessibility hint or announcement. The entrance
        // modifier must also be reviewed: it adds neither, and leaves the bubble's normal semantics untouched.
    }
}

// MARK: - Helpers

@MainActor
private extension ConversationMessageMotionUITests {
    /// The scroll fixture opened on Mara's chat, as `ConversationScrollingScreen.open()` does, plus `extraArguments`.
    static func openScrollFixture(extraArguments: [String]) -> ConversationScrollingScreen {
        let app = XCUIApplication()
        app.launchArguments += [
            "-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "conversation", "-msgr-ui-test-scroll",
        ] + extraArguments
        app.launch()
        let row = app.buttons["chat-row-mara-okafor"]
        XCTAssertTrue(row.waitForExistence(timeout: UIWait.standard), "Mara's chat row never appeared")
        row.tap()
        let screen = ConversationScrollingScreen(app: app)
        XCTAssertTrue(
            screen.body(ConversationScrollingScreen.newest).waitForExistence(timeout: UIWait.standard),
            "the scroll fixture's newest message never appeared"
        )
        return screen
    }

    /// Types `draft` into the composer, takes the keyboard down and waits for the screen to settle (as the pill
    /// suite does), so no keyboard transition moves the list when Send is tapped.
    func prepare(_ screen: ConversationScrollingScreen, draft: String) {
        screen.showKeyboard()
        screen.composer.typeText(draft)
        screen.setKeyboard(shown: false)
        _ = screen.settled("the draft typed, the keyboard down")
    }

    /// The composer no longer holds `text` (bounded, on the element's own value).
    func assertComposerCleared(_ screen: ConversationScrollingScreen, of text: String) {
        let cleared = NSPredicate(format: "NOT (value CONTAINS %@)", text)
        XCTAssertEqual(
            XCTWaiter.wait(
                for: [XCTNSPredicateExpectation(predicate: cleared, object: screen.composer)],
                timeout: UIWait.probe
            ),
            .completed,
            "the composer still holds the sent text: \(String(describing: screen.composer.value))"
        )
    }

    /// Waits on three consecutive snapshots with equal visible frames, bounded by UIWait.standard. Returns the id;
    /// duration is proved separately on the motion clock, never by accessibility round-trip latency.
    @discardableResult
    func assertSettled(
        _ app: XCUIApplication,
        body text: String,
        _ note: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> String? {
        let settled = Self.settledBody(of: text, in: app)
        XCTAssertNotNil(settled, "\"\(text)\" never settled visibly after \(note)", file: file, line: line)
        return settled?.id
    }

    /// The frame `text`'s body settles at: three consecutive snapshots agreeing to the half point, bounded.
    static func settledBody(of text: String, in app: XCUIApplication) -> (id: String, frame: CGRect)? {
        let deadline = Date().addingTimeInterval(UIWait.standard)
        var previous: CGRect?
        var agreeing = 0
        while Date() < deadline {
            guard let found = body(text, in: app) else {
                previous = nil
                agreeing = 0
                continue
            }
            if let previous, rounded(previous) == rounded(found.frame) {
                agreeing += 1
                if agreeing >= 2 {
                    return found
                }
            } else {
                agreeing = 0
            }
            previous = found.frame
        }
        return nil
    }

    /// The id and frame of the message body labelled `text`, from one accessibility snapshot (nil while absent or
    /// while the snapshot fails; a failed snapshot is paced, as `ConversationScrollingScreen.waitForLayout` does).
    static func body(_ text: String, in app: XCUIApplication) -> (id: String, frame: CGRect)? {
        guard let root = try? app.snapshot() else {
            RunLoop.current.run(until: Date().addingTimeInterval(ConversationScrollingScreen.failedSnapshotPause))
            return nil
        }
        var stack: [any XCUIElementSnapshot] = [root]
        var found: (id: String, frame: CGRect)?
        var list: CGRect?
        while let node = stack.popLast() {
            stack.append(contentsOf: node.children)
            if node.identifier == "conversation-messages", node.elementType == .scrollView {
                list = node.frame
            }
            if node.identifier.hasPrefix(bodyPrefix), node.label == text, node.frame.height > 0 {
                found = (String(node.identifier.dropFirst(bodyPrefix.count)), node.frame)
            }
        }
        guard let found, let list,
              found.frame.minY >= list.minY - 1, found.frame.maxY <= list.maxY + 1 else { return nil }
        return found
    }

    static func rounded(_ rect: CGRect) -> [CGFloat] {
        [rect.minX, rect.minY, rect.width, rect.height].map { ($0 * 2).rounded() / 2 }
    }

    /// The topmost fully visible message body of `layout`.
    static func firstVisible(_ layout: ConversationLayout) -> String? {
        layout.bodies.min { $0.value.minY < $1.value.minY }?.key
    }
}
