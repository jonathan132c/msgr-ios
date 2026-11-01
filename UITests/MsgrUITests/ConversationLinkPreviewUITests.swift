import XCTest

/// MSGR-5.13-IOS: the real composer generates a scripted metadata draft, then its messaging adapter runs
/// MessageSender → LibSignal ciphertext captured by a substituted HTTP relay → EnvelopeProcessor in the observed
/// database. The generated card is received (not inserted by the fixture) and survives a pinned-store restart.
/// The optional thumbnail transport is covered by MessageSenderLinkPreviewTests; this UI flow sends no thumbnail.
final class ConversationLinkPreviewUITests: XCTestCase {
    private static let link = "https://news.example/agreements/okafor?ref=msgr"
    private static let draft = "Here it is \(link) for tonight"
    /// `ConversationFixture.linkPreviewDraftTitle`: what the scripted Generate preview answers.
    private static let title = "What changed in the Okafor agreement"
    private static let nothingOpened = "none"

    override func setUp() {
        continueAfterFailure = false
    }

    /// AC1: Generate preview grows the composer bar with a ≥ 44 pt card; Send stores it with the text; after a
    /// terminate + relaunch onto the same store the sent card still renders hostname / title / description over the
    /// untouched text, and tapping it hands exactly the card's URL to the browser.
    @MainActor
    func testAGeneratedCardIsSentRenderedAfterRestartAndOpensItsURL() {
        let store = UUID().uuidString
        var app = Self.launch(mode: "fixture", store: store)
        let bar = Self.element("conversation-composer-bar", in: app)
        XCTAssertTrue(bar.waitForExistence(timeout: 10), "no composer bar")
        let composer = Self.element("conversation-composer", in: app)
        composer.tap()
        composer.typeText(Self.draft)

        let generate = app.buttons["conversation-generate-link-preview"]
        XCTAssertTrue(
            generate.waitForExistence(timeout: UIWait.standard),
            "Generate preview was not offered for the draft's link"
        )
        XCTAssertGreaterThanOrEqual(generate.frame.height, 44)
        let heightBefore = bar.frame.height
        generate.tap()

        let card = Self.element("conversation-link-preview-draft", in: app)
        XCTAssertTrue(card.waitForExistence(timeout: UIWait.standard), "no draft card after Generate preview")
        XCTAssertGreaterThanOrEqual(card.frame.height, 44, "the draft card is under 44 pt")
        XCTAssertTrue(
            Self.wait(for: bar, heightAbove: heightBefore, timeout: UIWait.standard),
            "the composer bar did not grow"
        )
        XCTAssertTrue(app.buttons["conversation-link-preview-remove"].exists, "no Remove for the draft card")

        app.buttons["conversation-send"].tap()
        let sentCard = Self.sentCard(in: app)
        XCTAssertTrue(sentCard.waitForExistence(timeout: 10), "the sent message shows no card")
        XCTAssertTrue(card.waitForNonExistence(timeout: UIWait.standard), "the draft card outlived the send")

        // Restart onto the same pinned store: the card is read back from the encrypted database.
        app.terminate()
        app = Self.launch(mode: "fixture", store: store)
        let restored = Self.sentCard(in: app)
        XCTAssertTrue(restored.waitForExistence(timeout: 10), "the sent card did not survive the restart")
        let messageID = String(restored.identifier.dropFirst("message-link-preview-".count))
        XCTAssertTrue(
            Self.element("message-time-\(messageID)", in: app).exists,
            "the card did not come through the incoming-message renderer"
        )
        XCTAssertFalse(Self.element("message-status-\(messageID)", in: app).exists)
        XCTAssertGreaterThanOrEqual(restored.frame.height, 44)
        XCTAssertTrue(restored.label.contains(Self.title), "the card lost its title: \(restored.label)")
        XCTAssertTrue(restored.label.contains("news.example"), "the card lost its hostname: \(restored.label)")
        let body = app.staticTexts.matching(NSPredicate(format: "label == %@", Self.draft)).firstMatch
        XCTAssertTrue(body.exists, "the original message text is not intact")

        let probe = Self.element("ui-test-opened-url", in: app)
        XCTAssertTrue(probe.waitForExistence(timeout: 10), "no opened-URL probe")
        XCTAssertEqual(probe.label, Self.nothingOpened, "rendering the card opened a URL")
        Self.expose(restored, in: app)
        restored.tap()
        XCTAssertTrue(
            Self.wait(for: probe, notLabel: Self.nothingOpened, timeout: UIWait.standard),
            "the card tap opened nothing"
        )
        XCTAssertEqual(probe.label, Self.link, "the card opened another URL")
    }

    /// AC1 / AC2: a received card (seeded as applied from its envelope) renders under its body with nothing fetched.
    @MainActor
    func testAReceivedCardRendersAndOpensOnlyOnTap() {
        let app = Self.launch(mode: "fixture", store: nil)
        let received = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH 'message-link-preview-' AND label CONTAINS %@", "Okafor & Co")
        ).firstMatch
        XCTAssertTrue(received.waitForExistence(timeout: 10), "the received card is missing")
        let probe = Self.element("ui-test-opened-url", in: app)
        XCTAssertTrue(probe.waitForExistence(timeout: 10))
        XCTAssertEqual(probe.label, Self.nothingOpened, "rendering a received card opened a URL")
        received.tap()
        XCTAssertTrue(Self.wait(for: probe, notLabel: Self.nothingOpened, timeout: UIWait.standard))
        XCTAssertEqual(probe.label, Self.link)
    }

    /// AC3: a failed Generate preview still sends the text, without a card.
    @MainActor
    func testAFailedPreviewStillSendsTheText() {
        let app = Self.launch(mode: "failing", store: nil)
        let composer = Self.element("conversation-composer", in: app)
        XCTAssertTrue(composer.waitForExistence(timeout: 10))
        composer.tap()
        let text = "No card for \(Self.link) please"
        composer.typeText(text)
        let generate = app.buttons["conversation-generate-link-preview"]
        XCTAssertTrue(generate.waitForExistence(timeout: UIWait.standard))
        generate.tap()
        XCTAssertTrue(Self.element("conversation-link-preview-failed", in: app)
            .waitForExistence(timeout: UIWait.standard))

        app.buttons["conversation-send"].tap()
        let sent = app.staticTexts.matching(NSPredicate(format: "label == %@", text)).firstMatch
        XCTAssertTrue(sent.waitForExistence(timeout: 10), "the text was not sent after a failed preview")
        XCTAssertFalse(Self.element("conversation-link-preview-failed", in: app).exists)
    }

    /// Preserve the original short-chat visibility; iOS 17's baseline does not bottom-align short content.
    @MainActor
    func testAShortChatKeepsItsOriginalMessagesVisible() {
        let app = Self.launch(mode: "fixture", store: nil, chats: "conversation")
        let first = Self.element("message-system-mara-okafor-system", in: app)
        let newest = Self.element("message-bubble-mara-okafor-1406", in: app)
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        XCTAssertTrue(newest.waitForExistence(timeout: 10))
        let list = app.scrollViews["conversation-messages"]
        XCTAssertGreaterThanOrEqual(first.frame.minY, list.frame.minY)
        XCTAssertLessThanOrEqual(newest.frame.maxY, list.frame.maxY)
        XCTAssertLessThan(first.frame.maxY, newest.frame.minY)
    }

    // MARK: - Helpers

    @MainActor
    private static func launch(mode: String, store: String?, chats: String = "conversation-links") -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += [
            "-msgr-ui-test-keychain", "registered",
            "-msgr-ui-test-chats", chats,
            "-msgr-ui-test-link-preview", mode,
        ]
        if let store {
            app.launchArguments += ["-msgr-ui-test-store", store]
        }
        app.launch()
        let row = app.buttons["chat-row-mara-okafor"]
        XCTAssertTrue(row.waitForExistence(timeout: 10), "Mara's chat row never appeared")
        row.tap()
        return app
    }

    @MainActor
    private static func expose(_ restored: XCUIElement, in app: XCUIApplication) {
        let scroll = app.scrollViews["conversation-messages"]
        let reopenedBar = element("conversation-composer-bar", in: app)
        func fullyVisible() -> Bool {
            restored.isHittable && restored.frame.minY >= scroll.frame.minY
                && restored.frame.maxY <= min(scroll.frame.maxY, reopenedBar.frame.minY)
        }
        for _ in 0 ..< 3 where !fullyVisible() {
            scroll.swipeUp()
        }
        XCTAssertTrue(
            fullyVisible(),
            "card=\(restored.frame), scroll=\(scroll.frame), composer=\(reopenedBar.frame), "
                + "hittable=\(restored.isHittable)\n\(app.debugDescription)"
        )
    }

    /// The sent card: the scripted Generate preview's title, which the seeded received card does not carry.
    @MainActor
    private static func sentCard(in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH 'message-link-preview-' AND label CONTAINS %@", title)
        ).firstMatch
    }

    @MainActor
    private static func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    @MainActor
    private static func wait(for element: XCUIElement, notLabel label: String, timeout: TimeInterval) -> Bool {
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label != %@", label), object: element)
        return XCTWaiter.wait(for: [changed], timeout: timeout) == .completed
    }

    /// Waits until `element`'s measured height exceeds `height`: a layout change, not mere presence.
    @MainActor
    private static func wait(for element: XCUIElement, heightAbove height: CGFloat, timeout: TimeInterval) -> Bool {
        let grown = NSPredicate { _, _ in element.frame.height > height + 1 }
        return XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: grown, object: element)], timeout: timeout)
            == .completed
    }
}
