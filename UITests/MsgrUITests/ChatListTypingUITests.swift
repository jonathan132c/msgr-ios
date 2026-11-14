import XCTest

/// MSGR-22.4-IOS: typing in the chat list (design/msgr/ChatListTyping.dc.html) over the Main artboard's seven rows.
/// A UI-test launch builds no delivery, so `-msgr-ui-test-typing <scenario>` (UITestChatListTyping, DEBUG only) feeds
/// a held-clock typing state that the rows read through the production seam (`LiveChatListTyping`, preference gate
/// included); the production EnvelopeProcessor feed is pinned by TypingGroupRoutingTests / ChatListTypingWiringTests.
/// Every wait is on the element's own state, bounded by `UIWait.standard`. The invisible `ui-test-typing-timelines`
/// probe (UITestChatListTypingProbeView) lists the rows whose typing timeline is running.
final class ChatListTypingUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    // MARK: - AC1 / AC9

    @MainActor
    func testMarasRowSaysTypingAloneWithItsTimeAndBadgeIntact() {
        let app = Self.launch(typing: "mara")
        let mara = app.buttons["chat-row-mara-okafor"]

        XCTAssertTrue(Self.waitForLabel(of: mara, "Mara Okafor, 14:06, 2 unread, typing"), "Mara's row never typed")
        XCTAssertEqual(mara.value as? String, "", "the hidden preview is still read while Mara types")
        XCTAssertEqual(app.buttons.matching(Self.rowPredicate).count, 7)
        let others = app.buttons.matching(Self.rowPredicate).allElementsBoundByIndex
        for row in others where row.identifier != "chat-row-mara-okafor" {
            XCTAssertFalse(row.label.contains("typing"), "\(row.identifier) shows typing")
        }
        // The dots are hidden from accessibility: no 4 pt element exists inside the row. (XCUITest's automation tree
        // still lists the drawn line as a static text, as it lists an unchanged row's verified check; the row's ONE
        // VoiceOver element is the button above, labelled with the trailing phrase.)
        let dots = app.descendants(matching: .any).allElementsBoundByIndex.filter { element in
            let frame = element.frame
            return frame.width > 0 && frame.width <= 6 && frame.height <= 6
                && mara.frame.contains(CGPoint(x: frame.midX, y: frame.midY))
        }
        XCTAssertEqual(dots.map(\.frame), [], "a typing dot is exposed to accessibility")
    }

    // MARK: - AC3

    @MainActor
    func testTheGroupRowReadsOneTwoAndThreeTypers() {
        for (scenario, copy) in [
            ("group-1", "Ines is typing"),
            ("group-2", "Ines and Jonas are typing"),
            ("group-3", "3 people are typing"),
        ] {
            let app = Self.launch(typing: scenario)
            let group = app.buttons["chat-row-tenants-union"]
            XCTAssertTrue(Self.waitForLabel(of: group, "Tenants Union, 13:40, \(copy)"), "\(scenario): \(group.label)")
            app.terminate()
        }
    }

    // MARK: - AC5

    @MainActor
    func testTypingIndicatorsOffMutedAndBlockedNeverShowTyping() {
        for extra in [
            ["-msgr-ui-test-typing-indicators", "off"],
            ["-msgr-ui-test-typing-flags", "muted"],
            ["-msgr-ui-test-typing-flags", "blocked"],
        ] {
            // `three-rows` keeps Jonas Reyes typing as the control: proof the entry reached the list at all.
            let app = Self.launch(typing: "three-rows", extra: extra)
            let jonas = app.buttons["chat-row-jonas-reyes"]
            let mara = app.buttons["chat-row-mara-okafor"]
            if extra[0] == "-msgr-ui-test-typing-indicators" {
                XCTAssertFalse(
                    Self.waitForLabel(of: jonas, "Jonas Reyes, Yesterday, typing", timeout: 3),
                    "typing showed with Typing indicators off"
                )
            } else {
                XCTAssertTrue(Self.waitForLabel(of: jonas, "Jonas Reyes, Yesterday, typing"), "the control never typed")
            }
            XCTAssertFalse(mara.label.contains("typing"), "\(extra): Mara's row typed")
            XCTAssertEqual(mara.value as? String, "Call me when you're free", "\(extra)")
            app.terminate()
        }
    }

    /// A pending message request is never a row of the chat list, and its row on the Message requests screen never
    /// types, while its typing entry is live (Jonas Reyes types beside it as the control).
    @MainActor
    func testAPendingRequestNeverShowsTyping() {
        let app = Self.launch(typing: "request")
        XCTAssertTrue(
            Self.waitForLabel(of: app.buttons["chat-row-jonas-reyes"], "Jonas Reyes, Yesterday, typing"),
            "the control never typed"
        )
        XCTAssertFalse(app.buttons["chat-row-\(Self.requestID)"].exists, "the request is listed with the chats")
        let rows = app.buttons.matching(Self.rowPredicate).allElementsBoundByIndex
        for row in rows where row.identifier != "chat-row-jonas-reyes" {
            XCTAssertFalse(row.label.contains("typing"), "\(row.identifier) shows typing")
        }

        app.buttons["chats-message-request"].tap()
        let request = app.buttons["chat-row-\(Self.requestID)"]
        XCTAssertTrue(request.waitForExistence(timeout: UIWait.standard), "the request is not in the requests list")
        XCTAssertFalse(request.label.contains("typing"), "the pending request shows typing: \(request.label)")
        XCTAssertEqual(request.value as? String, "Hi", "the request's preview was replaced")
    }

    // MARK: - AC4

    /// A typing row's timeline runs while the row is on screen and stops once it leaves — scrolled off, or covered by
    /// a pushed conversation — and runs again when it comes back (the probe lists the RUNNING timelines).
    @MainActor
    func testARowsTimelineStopsWhenItLeavesTheScreen() {
        // 20 older conversations below the artboard's seven make the list long enough to scroll Mara off screen.
        let app = Self.launch(typing: "three-rows", extra: ["-msgr-ui-test-typing-filler", "20"])
        let probe = app.descendants(matching: .any)["ui-test-typing-timelines"]
        let mara = app.buttons["chat-row-mara-okafor"]
        XCTAssertTrue(Self.waitForLabel(of: mara, "Mara Okafor, 14:06, 2 unread, typing"))
        XCTAssertTrue(
            Self.waitForLabel(of: probe, containing: "mara-okafor"),
            "Mara's timeline never ran: \(probe.label)"
        )

        // Scrolled off: swipe until Mara's row is no longer on screen (bounded).
        for _ in 0 ..< 4 where mara.exists && mara.isHittable {
            app.swipeUp()
        }
        XCTAssertFalse(mara.exists && mara.isHittable, "the list never scrolled Mara's row off screen")
        XCTAssertTrue(
            Self.waitForLabel(of: probe, notContaining: "mara-okafor"),
            "Mara's timeline kept running off screen: \(probe.label)"
        )
        for _ in 0 ..< 6 where !(mara.exists && mara.isHittable) {
            app.swipeDown()
        }
        XCTAssertTrue(Self.waitForLabel(of: probe, containing: "mara-okafor"), "Mara's timeline did not resume")

        // Covered: opening Jonas's conversation takes every row off screen.
        app.buttons["chat-row-jonas-reyes"].tap()
        XCTAssertTrue(Self.waitForLabel(of: probe, "none"), "a covered row's timeline kept running: \(probe.label)")
    }

    // MARK: - AC6

    @MainActor
    func testUnderReduceMotionTheDotsStayStillForTwoSeconds() {
        let app = Self.launch(typing: "mara", extra: ["-msgr-ui-test-reduce-motion"])
        let mara = app.buttons["chat-row-mara-okafor"]
        XCTAssertTrue(Self.waitForLabel(of: mara, "Mara Okafor, 14:06, 2 unread, typing"))
        // The reduced line runs no timeline at all (its dots are drawn once, at 90 %: ChatRowTypingTests).
        XCTAssertEqual(app.descendants(matching: .any)["ui-test-typing-timelines"].label, "none")

        let before = mara.screenshot().pngRepresentation
        // Deliberate bounded sampling: the assertion IS that nothing changes over these 2 s.
        _ = XCTWaiter().wait(for: [XCTestExpectation(description: "2 s of stillness")], timeout: 2)
        let after = mara.screenshot().pngRepresentation

        XCTAssertEqual(before, after, "the typing row moved under Reduce Motion")
    }

    // MARK: - AC10

    /// Three conversations type at once and TWO of them start off screen: Mara (pinned, on top) plus the two oldest of
    /// 20 filler conversations below the artboard's seven. Scrolling the fillers on shows their live entries; a filler
    /// scrolled past with no entry never types, and Mara still types once she is scrolled back.
    @MainActor
    func testThreeConversationsTypeAtOnceAndARowScrolledOnShowsItsLiveEntry() {
        let app = Self.launch(typing: "three-offscreen", extra: ["-msgr-ui-test-typing-filler", "20"])
        let mara = app.buttons["chat-row-mara-okafor"]
        let filler18 = app.buttons["chat-row-filler-18"]
        let filler19 = app.buttons["chat-row-filler-19"]
        XCTAssertTrue(Self.waitForLabel(of: mara, "Mara Okafor, 14:06, 2 unread, typing"), "Mara's row never typed")

        // The precondition: both other typing rows are off screen at launch.
        XCTAssertFalse(filler18.exists && filler18.isHittable, "filler-18's typing row is on screen at launch")
        XCTAssertFalse(filler19.exists && filler19.isHittable, "filler-19's typing row is on screen at launch")

        // Scroll them on (bounded).
        for _ in 0 ..< 8 where !(filler19.exists && filler19.isHittable) {
            app.swipeUp()
        }
        XCTAssertTrue(filler19.exists && filler19.isHittable, "the list never scrolled filler-19 on screen")
        XCTAssertTrue(Self.waitForLabel(of: filler19, containing: ", typing"), "filler-19 lost its entry")
        XCTAssertTrue(Self.waitForLabel(of: filler18, containing: ", typing"), "filler-18 lost its entry")
        let quiet = app.buttons["chat-row-filler-17"]
        XCTAssertTrue(quiet.exists, "filler-17 is not on screen beside the typing rows")
        XCTAssertFalse(quiet.label.contains("typing"), "a filler with no entry types: \(quiet.label)")

        // No cap: Mara's entry is still live once she is scrolled back on.
        for _ in 0 ..< 8 where !(mara.exists && mara.isHittable) {
            app.swipeDown()
        }
        XCTAssertTrue(Self.waitForLabel(of: mara, "Mara Okafor, 14:06, 2 unread, typing"), "Mara's row lost its entry")
    }

    // MARK: - Helpers

    @MainActor
    private static func launch(typing scenario: String, extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += [
            "-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "artboard",
            "-msgr-ui-test-typing", scenario,
        ] + extra
        app.launch()
        XCTAssertTrue(app.staticTexts["title-chats"].waitForExistence(timeout: UIWait.standard), "Chats never appeared")
        XCTAssertTrue(
            app.buttons.matching(rowPredicate).firstMatch.waitForExistence(timeout: UIWait.standard),
            "no conversation row appeared"
        )
        return app
    }

    /// The artboard's pending message request (`ChatListFixture.requestID`).
    private static let requestID = "request-unknown"

    /// Waits until the element's label contains (or, with `notContaining`, no longer contains) `fragment`, bounded.
    @MainActor
    private static func waitForLabel(of element: XCUIElement, containing fragment: String) -> Bool {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS %@", fragment),
            object: element
        )
        return XCTWaiter.wait(for: [expectation], timeout: UIWait.standard) == .completed
    }

    @MainActor
    private static func waitForLabel(of element: XCUIElement, notContaining fragment: String) -> Bool {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "NOT (label CONTAINS %@)", fragment),
            object: element
        )
        return XCTWaiter.wait(for: [expectation], timeout: UIWait.standard) == .completed
    }

    /// Computed, not stored: NSPredicate is not Sendable.
    private static var rowPredicate: NSPredicate {
        NSPredicate(format: "identifier BEGINSWITH 'chat-row-'")
    }

    /// Waits on the element's own label, bounded.
    @MainActor
    private static func waitForLabel(
        of element: XCUIElement,
        _ label: String,
        timeout: TimeInterval = UIWait.standard
    ) -> Bool {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", label),
            object: element
        )
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }
}
