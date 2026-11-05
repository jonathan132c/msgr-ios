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
        XCTAssertTrue(quote.waitForExistence(timeout: UIWait.standard), "no quoted reply block")
        XCTAssertTrue(quote.label.contains("Mara Okafor"), quote.label)
        XCTAssertTrue(quote.label.contains("Did the draft agreement come through?"), quote.label)

        let reply = Self.element("message-body-mara-okafor-1402", in: app)
        XCTAssertTrue(reply.waitForExistence(timeout: UIWait.standard), "no outgoing reply")
        XCTAssertEqual(reply.label, "Yes, reading it now. Sending notes tonight.")
        XCTAssertLessThanOrEqual(quote.frame.maxY, reply.frame.minY, "the quote is not above the outgoing body")
        let bubble = Self.element("message-bubble-mara-okafor-1402", in: app)
        XCTAssertTrue(bubble.exists, "no outgoing bubble")
        XCTAssertTrue(bubble.frame.contains(quote.frame), "the quote is not inside the outgoing bubble")

        let status = Self.element("message-status-mara-okafor-1402", in: app)
        XCTAssertTrue(status.exists, "no status line")
        XCTAssertTrue(status.label.hasSuffix("Read"), status.label)

        let typing = Self.element("conversation-typing", in: app)
        XCTAssertTrue(typing.waitForExistence(timeout: UIWait.standard), "no typing row")
        XCTAssertEqual(typing.label, "Mara is typing")

        let composer = app.textViews["conversation-composer"].exists
            ? app.textViews["conversation-composer"]
            : app.textFields["conversation-composer"]
        XCTAssertTrue(composer.exists, "no composer field")
        XCTAssertEqual(composer.placeholderValue, "Message")

        let video = app.buttons["conversation-video-call"]
        let voice = app.buttons["conversation-voice-call"]
        XCTAssertTrue(video.exists && voice.exists, "the call buttons are missing")
        XCTAssertTrue(video.isEnabled, "Video call is disabled in an accepted 1:1 chat (MSGR-8.4-IOS)")
        XCTAssertTrue(voice.isEnabled, "Voice call is disabled in an accepted 1:1 chat (MSGR-8.3-IOS)")

        // MSGR-5.5-IOS: Add attachment and Record voice message are live controls.
        let attachment = app.buttons["conversation-add-attachment"]
        let record = app.buttons["conversation-record-voice"]
        XCTAssertTrue(attachment.exists && record.exists, "the composer buttons are missing")
        XCTAssertTrue(attachment.isEnabled, "Add attachment is disabled")
        XCTAssertTrue(record.isEnabled, "Record voice message is disabled")
    }

    @MainActor
    func testEveryControlIsAtLeast44PointsAndTypingOffersSend() {
        let app = Self.openConversation()
        XCTAssertTrue(Self.element("conversation-title", in: app).waitForExistence(timeout: 10))

        for identifier in [
            "conversation-back",
            "conversation-timer-button",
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
        XCTAssertTrue(send.waitForExistence(timeout: UIWait.standard), "Send never replaced Record voice message")
        XCTAssertGreaterThanOrEqual(send.frame.height, 44)
        XCTAssertGreaterThanOrEqual(send.frame.width, 44)
    }

    @MainActor
    func testBackReturnsToTheChatList() {
        let app = Self.openConversation()
        XCTAssertTrue(Self.element("conversation-title", in: app).waitForExistence(timeout: 10))
        XCTAssertFalse(app.tabBars.firstMatch.isHittable, "the tab bar shows over the conversation")

        app.buttons["conversation-back"].tap()

        XCTAssertTrue(
            app.staticTexts["title-chats"].waitForExistence(timeout: UIWait.standard),
            "Back did not return to Chats"
        )
    }

    // MARK: - Safety numbers (MSGR-2.7-IOS)

    /// AC4 + the Verify screen: the unverified fixture contact draws no check; since MSGR-18.2-IOS the header's avatar
    /// and name open the contact profile, whose Verify safety number row opens the screen with 12 digit groups, the QR
    /// code, Scan code and an off Mark as verified toggle; Back returns to the profile. The UI-test launch pins the
    /// safety number (`FixtureSafetyNumbers`).
    @MainActor
    func testTheContactProfileOpensVerifySafetyNumberAndAnUnverifiedContactHasNoBadge() {
        let app = Self.openConversation()
        XCTAssertTrue(Self.element("conversation-title", in: app).waitForExistence(timeout: 10))
        XCTAssertFalse(Self.element("conversation-verified", in: app).exists, "an unverified contact shows the badge")

        let entry = Self.element("conversation-contact-profile", in: app)
        XCTAssertTrue(entry.exists, "no way into the contact profile")
        XCTAssertGreaterThanOrEqual(entry.frame.height, 44)
        entry.tap()
        let row = Self.element("contact-profile-verify", in: app)
        XCTAssertTrue(row.waitForExistence(timeout: UIWait.standard), "the header did not open the contact profile")
        XCTAssertFalse(Self.element("safety-number-title", in: app).exists, "the header opened Verify directly")
        XCTAssertEqual(row.label, "Verify safety number")
        XCTAssertEqual(row.value as? String, "Not verified")
        row.tap()

        let title = Self.element("safety-number-title", in: app)
        XCTAssertTrue(title.waitForExistence(timeout: UIWait.standard), "Verify safety number never opened")
        XCTAssertEqual(title.label, "Verify safety number")
        XCTAssertTrue(
            Self.element("safety-number-qr", in: app).waitForExistence(timeout: UIWait.standard),
            "no QR code"
        )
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

        XCTAssertTrue(
            Self.element("contact-profile-verify", in: app).waitForExistence(timeout: UIWait.standard),
            "Back did not return to the contact profile"
        )
        app.buttons["contact-profile-back"].tap()
        XCTAssertTrue(
            Self.element("conversation-title", in: app).waitForExistence(timeout: UIWait.standard),
            "Back did not return to the conversation"
        )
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
        XCTAssertEqual(
            XCTWaiter.wait(for: [expectation], timeout: UIWait.standard),
            .completed,
            "the counter did not advance"
        )

        let status = Self.element("message-status-mara-okafor-1402", in: app)
        XCTAssertTrue(status.waitForExistence(timeout: UIWait.standard), "no status line")
        XCTAssertTrue(status.label.hasPrefix("Edited · "), status.label)
        XCTAssertTrue(Self.element("message-reactions-mara-okafor-1402", in: app).exists, "no reaction pills")
    }

    // MARK: - Disappearing messages (MSGR-5.3-IOS)

    /// AC5: the header's timer button opens Disappearing messages: the nine options in the artboard's order and labels
    /// (design/msgr/Timer.dc.html), the fixture's 1-week timer selected (the row drawn with the accent ring and dot —
    /// `TimerStyleTests` pins those colors — announces "Selected"), the three footnotes verbatim; Custom time opens the
    /// duration picker. Back returns to the conversation, whose subtitle reads the timer.
    @MainActor
    func testTheTimerScreenListsTheArtboardsOptionsAndCustomTimeOpensAPicker() {
        let app = Self.openConversation()
        XCTAssertTrue(Self.element("conversation-title", in: app).waitForExistence(timeout: 10))
        let subtitle = Self.element("conversation-subtitle", in: app)
        XCTAssertTrue(subtitle.waitForExistence(timeout: UIWait.standard), "no timer subtitle")
        XCTAssertTrue(subtitle.label.contains("Disappears after 1 week"), subtitle.label)

        let timerButton = app.buttons["conversation-timer-button"]
        XCTAssertTrue(timerButton.exists, "no timer button in the header")
        timerButton.tap()

        let title = Self.element("timer-title", in: app)
        XCTAssertTrue(title.waitForExistence(timeout: UIWait.standard), "the Timer screen never opened")
        XCTAssertEqual(title.label, "Disappearing messages")

        Self.assertTheNineOptionsInArtboardOrder(in: app)
        let selected = app.buttons["timer-option-1-week"]
        XCTAssertTrue(selected.isSelected, "the conversation's 1-week timer is not the selected (accent-ring) row")
        XCTAssertEqual(selected.value as? String, "Selected")
        XCTAssertFalse(app.buttons["timer-option-off"].isSelected)

        Self.assertTheThreeFootnotes(in: app)

        app.buttons["timer-option-custom-time"].tap()
        XCTAssertTrue(
            Self.element("timer-duration-picker", in: app).waitForExistence(timeout: UIWait.standard),
            "Custom time did not open the duration picker"
        )
        XCTAssertTrue(app.buttons["timer-custom-set"].exists)
        app.buttons["timer-custom-cancel"].tap()

        app.buttons["timer-back"].tap()
        XCTAssertTrue(
            Self.element("conversation-title", in: app).waitForExistence(timeout: UIWait.standard),
            "Back did not return"
        )
    }

    /// The nine radio rows, in the artboard's order (top to bottom), with its labels, each at least 44 pt.
    @MainActor
    private static func assertTheNineOptionsInArtboardOrder(in app: XCUIApplication) {
        let expected = [
            ("timer-option-off", "Off"),
            ("timer-option-30-seconds", "30 seconds"),
            ("timer-option-5-minutes", "5 minutes"),
            ("timer-option-1-hour", "1 hour"),
            ("timer-option-8-hours", "8 hours"),
            ("timer-option-1-day", "1 day"),
            ("timer-option-1-week", "1 week"),
            ("timer-option-4-weeks", "4 weeks"),
            ("timer-option-custom-time", "Custom time"),
        ]
        var previousY = -CGFloat.greatestFiniteMagnitude
        for (identifier, label) in expected {
            let row = app.buttons[identifier]
            XCTAssertTrue(row.waitForExistence(timeout: UIWait.standard), "\(identifier) is missing")
            XCTAssertEqual(row.label, label)
            XCTAssertGreaterThan(row.frame.minY, previousY, "\(identifier) is out of the artboard's order")
            XCTAssertGreaterThanOrEqual(row.frame.height, 44, identifier)
            previousY = row.frame.minY
        }
    }

    /// The three footnotes, verbatim.
    @MainActor
    private static func assertTheThreeFootnotes(in app: XCUIApplication) {
        for (identifier, text) in [
            ("timer-footnote-for-you", "The countdown starts when you send."),
            ("timer-footnote-for-them", "The countdown starts when they read it."),
            ("timer-footnote-backups", "Timers under 1 day are never backed up."),
        ] {
            let note = element(identifier, in: app)
            XCTAssertTrue(note.waitForExistence(timeout: UIWait.standard), "\(identifier) is missing")
            XCTAssertTrue(note.label.contains(text), note.label)
        }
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
