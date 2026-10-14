import XCTest

/// MSGR-4.6-IOS: the conversation screen against the Conversation artboard (design/msgr/Conversation.dc.html), on the
/// DEBUG-only seeded launch: an in-memory keychain holding a registration and a throwaway encrypted database seeded
/// with
/// the artboard's chat (`-msgr-ui-test-chats conversation`, `ConversationFixture`), no-op messaging and a pinned clock.
/// Opening it from the chat row also proves the chat list's `onOpen` seam. Nothing here reaches a server.
final class ConversationUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testTheSeededConversationShowsHeaderQuoteStatusTypingAndComposer() {
        let app = Self.openConversation()

        let title = Self.element("conversation-title", in: app)
        XCTAssertTrue(title.waitForExistence(timeout: 10), "the conversation never opened")
        XCTAssertEqual(title.label, "Mara Okafor")

        let quote = Self.element("conversation-quote", in: app)
        XCTAssertTrue(quote.waitForExistence(timeout: 5), "no quoted reply block")
        XCTAssertTrue(quote.label.contains("Mara Okafor"), quote.label)
        XCTAssertTrue(quote.label.contains("Did the draft agreement come through?"), quote.label)

        let reply = Self.element("message-body-mara-okafor-1402", in: app)
        XCTAssertTrue(reply.waitForExistence(timeout: 5), "no outgoing reply")
        XCTAssertEqual(reply.label, "Yes, reading it now. Sending notes tonight.")
        XCTAssertLessThanOrEqual(quote.frame.maxY, reply.frame.minY, "the quote is not above the outgoing body")
        let bubble = Self.element("message-bubble-mara-okafor-1402", in: app)
        XCTAssertTrue(bubble.exists, "no outgoing bubble")
        XCTAssertTrue(bubble.frame.contains(quote.frame), "the quote is not inside the outgoing bubble")

        let status = Self.element("message-status-mara-okafor-1402", in: app)
        XCTAssertTrue(status.exists, "no status line")
        XCTAssertTrue(status.label.hasSuffix("Read"), status.label)

        let typing = Self.element("conversation-typing", in: app)
        XCTAssertTrue(typing.waitForExistence(timeout: 5), "no typing row")
        XCTAssertEqual(typing.label, "Mara is typing")

        let composer = app.textViews["conversation-composer"].exists
            ? app.textViews["conversation-composer"]
            : app.textFields["conversation-composer"]
        XCTAssertTrue(composer.exists, "no composer field")
        XCTAssertEqual(composer.placeholderValue, "Message")

        let video = app.buttons["conversation-video-call"]
        let voice = app.buttons["conversation-voice-call"]
        XCTAssertTrue(video.exists && voice.exists, "the call buttons are missing")
        XCTAssertFalse(video.isEnabled, "Video call is enabled before MSGR-8.3-IOS")
        XCTAssertFalse(voice.isEnabled, "Voice call is enabled before MSGR-8.3-IOS")

        // MSGR-11.14-IOS: the inert composer buttons are disabled, not announced as live controls.
        let attachment = app.buttons["conversation-add-attachment"]
        let record = app.buttons["conversation-record-voice"]
        XCTAssertTrue(attachment.exists && record.exists, "the composer buttons are missing")
        XCTAssertFalse(attachment.isEnabled, "Add attachment is enabled before MSGR-5.5-IOS")
        XCTAssertFalse(record.isEnabled, "Record voice message is enabled before MSGR-5.5-IOS")
    }

    @MainActor
    func testEveryControlIsAtLeast44PointsAndTypingOffersSend() {
        let app = Self.openConversation()
        XCTAssertTrue(Self.element("conversation-title", in: app).waitForExistence(timeout: 10))

        for identifier in [
            "conversation-back",
            "conversation-video-call",
            "conversation-voice-call",
            "conversation-add-attachment",
            "conversation-record-voice",
        ] {
            let button = app.buttons[identifier]
            XCTAssertTrue(button.exists, identifier)
            XCTAssertGreaterThanOrEqual(button.frame.height, 44, identifier)
            XCTAssertGreaterThanOrEqual(button.frame.width, 44, identifier)
        }

        let composer = app.textViews["conversation-composer"].exists
            ? app.textViews["conversation-composer"]
            : app.textFields["conversation-composer"]
        composer.tap()
        composer.typeText("On my way")
        let send = app.buttons["conversation-send"]
        XCTAssertTrue(send.waitForExistence(timeout: 5), "Send never replaced Record voice message")
        XCTAssertGreaterThanOrEqual(send.frame.height, 44)
        XCTAssertGreaterThanOrEqual(send.frame.width, 44)
    }

    @MainActor
    func testBackReturnsToTheChatList() {
        let app = Self.openConversation()
        XCTAssertTrue(Self.element("conversation-title", in: app).waitForExistence(timeout: 10))
        XCTAssertFalse(app.tabBars.firstMatch.isHittable, "the tab bar shows over the conversation")

        app.buttons["conversation-back"].tap()

        XCTAssertTrue(app.staticTexts["title-chats"].waitForExistence(timeout: 5), "Back did not return to Chats")
    }

    // MARK: - Safety numbers (MSGR-2.7-IOS)

    /// AC4 + the Verify screen: the unverified fixture contact draws no check; the header's avatar and name open
    /// Verify safety number with 12 digit groups, the QR code, Scan code and an off Mark as verified toggle; Back
    /// returns to the conversation. The UI-test launch pins the safety number (`FixtureSafetyNumbers`).
    @MainActor
    func testTheHeaderOpensVerifySafetyNumberAndAnUnverifiedContactHasNoBadge() {
        let app = Self.openConversation()
        XCTAssertTrue(Self.element("conversation-title", in: app).waitForExistence(timeout: 10))
        XCTAssertFalse(Self.element("conversation-verified", in: app).exists, "an unverified contact shows the badge")

        let entry = Self.element("conversation-safety-number", in: app)
        XCTAssertTrue(entry.exists, "no way into Verify safety number")
        XCTAssertGreaterThanOrEqual(entry.frame.height, 44)
        entry.tap()

        let title = Self.element("safety-number-title", in: app)
        XCTAssertTrue(title.waitForExistence(timeout: 5), "Verify safety number never opened")
        XCTAssertEqual(title.label, "Verify safety number")
        XCTAssertTrue(Self.element("safety-number-qr", in: app).waitForExistence(timeout: 5), "no QR code")
        let groups = app.descendants(matching: .any).matching(identifier: "safety-number-group")
        XCTAssertEqual(groups.count, 12)
        XCTAssertTrue(groups.allElementsBoundByIndex.allSatisfy { $0.label.count == 5 })
        let scan = app.buttons["safety-number-scan"]
        XCTAssertTrue(scan.exists, "no Scan code")
        XCTAssertGreaterThanOrEqual(scan.frame.height, 44)
        let toggle = app.switches["safety-number-mark-verified"]
        XCTAssertTrue(toggle.exists, "no Mark as verified")
        XCTAssertEqual(toggle.value as? String, "0", "an unverified contact's toggle is on")

        app.buttons["safety-number-back"].tap()

        XCTAssertTrue(Self.element("conversation-title", in: app).waitForExistence(timeout: 5), "Back did not return")
    }

    // MARK: - Pins, edits and reactions (MSGR-5.7-IOS)

    /// AC3: four pins seeded in order (`-msgr-ui-test-chats conversation-pinned`), so the fourth released the oldest:
    /// the banner shows the newest pin with "1 of 3", and a tap advances it to "2 of 3". The edited reply reads
    /// "Edited ·" and carries its reaction pills.
    @MainActor
    func testThreePinsShowTheNewestInTheBannerAndATapAdvancesTheCounter() {
        let app = Self.openConversation(fixture: "conversation-pinned")

        let banner = Self.element("conversation-pinned-banner", in: app)
        XCTAssertTrue(banner.waitForExistence(timeout: 10), "no pinned banner")
        XCTAssertGreaterThanOrEqual(banner.frame.height, 44)
        let text = Self.element("conversation-pinned-text", in: app)
        XCTAssertEqual(text.label, "Pinned: Free at 6. Calling then.")
        let counter = Self.element("conversation-pinned-counter", in: app)
        XCTAssertEqual(counter.label, "1 of 3")

        banner.tap()

        let advanced = NSPredicate(format: "label == '2 of 3'")
        let expectation = XCTNSPredicateExpectation(predicate: advanced, object: counter)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 5), .completed, "the counter did not advance")

        let status = Self.element("message-status-mara-okafor-1402", in: app)
        XCTAssertTrue(status.waitForExistence(timeout: 5), "no status line")
        XCTAssertTrue(status.label.hasPrefix("Edited · "), status.label)
        XCTAssertTrue(Self.element("message-reactions-mara-okafor-1402", in: app).exists, "no reaction pills")
    }

    // MARK: - Helpers

    @MainActor
    private static func openConversation(fixture: String = "conversation") -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", fixture]
        app.launch()
        let row = app.buttons["chat-row-mara-okafor"]
        XCTAssertTrue(row.waitForExistence(timeout: 10), "Mara's chat row never appeared")
        row.tap()
        return app
    }

    @MainActor
    private static func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }
}
