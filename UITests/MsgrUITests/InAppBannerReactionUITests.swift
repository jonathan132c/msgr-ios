import XCTest

/// MSGR-19.5-IOS AC2 / AC3 / AC5, driven: Mara's reaction to this account's text, photo or file arrives through the
/// opt-in encrypted relay (`-msgr-ui-test-in-app-banner`: real Signal sessions, the production coordinator and its
/// `onReaction` callback — only transport is substituted) while the app is open. Over another chat it raises the
/// MSGR-19.2-IOS banner titled "Mara Okafor" with "Mara Okafor loves your message" (MSGR-5.26-IOS: the fixture reacts
/// ❤️, and the copy follows the emoji, never the text / photo / file); with her chat on screen, or for her reaction to
/// her OWN message, nothing appears. Every negative assertion follows the relay's terminal completion signal, which
/// waits for the banner decision itself — never a sleep.
@MainActor
final class InAppBannerReactionUITests: XCTestCase {
    private var launched: XCUIApplication?

    override func setUp() {
        continueAfterFailure = false
    }

    func testAReactionToMyTextOverAnotherChatShowsTheBanner() {
        let app = launch()
        openConversation("banner-dad", name: "Dad", in: app)

        react("comment", in: app)

        assertBanner(app, body: "Mara Okafor loves your message")
        attachScreen("reaction-banner-comment")
    }

    /// The banner routes by the reacted message: a tap from the chat list opens her chat.
    func testTappingTheReactionBannerOpensHerChat() {
        let app = launch()
        react("comment", in: app)
        assertBanner(app, body: "Mara Okafor loves your message")

        app.buttons["in-app-banner-open"].tap()

        wait(element("conversation-title", in: app), label: "Mara Okafor")
    }

    func testAReactionToMyPhotoOrFileSaysYourMessage() {
        let app = launch()
        react("photo", in: app)
        assertBanner(app, body: "Mara Okafor loves your message")
        attachScreen("reaction-banner-photo")
        app.buttons["in-app-banner-dismiss"].tap()
        XCTAssertTrue(element("in-app-banner", in: app).waitForNonExistence(timeout: 5))

        react("file", in: app)
        assertBanner(app, body: "Mara Okafor loves your message")
        attachScreen("reaction-banner-file")
    }

    func testWithHerChatOnScreenNoBannerAppears() {
        let app = launch()
        openConversation("mara-okafor", name: "Mara Okafor", in: app)

        react("comment", in: app)

        XCTAssertFalse(element("in-app-banner", in: app).exists, "a banner covered the chat that was reacted in")
    }

    /// AC5: her reaction to a message SHE wrote is not owed to this account.
    func testHerReactionToHerOwnMessageRaisesNothing() {
        let app = launch()
        send("mara", in: app)
        app.buttons["in-app-banner-dismiss"].tap()
        XCTAssertTrue(element("in-app-banner", in: app).waitForNonExistence(timeout: 5))

        react("own", in: app)

        XCTAssertFalse(element("in-app-banner", in: app).exists, "a reaction to her own message raised a banner")
    }

    // MARK: - Helpers

    func launch() -> XCUIApplication {
        let app = MsgrLaunch.app(arguments: [
            "-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "conversation",
            "-msgr-ui-test-in-app-banner", "-msgr-ui-test-banner-clock", "-msgr-ui-test-banner-screenshots-off",
            "-msgr-ui-test-reduce-motion",
        ])
        launched = app
        wait(element("banner-relay-state", in: app), label: "ready")
        return app
    }

    func react(_ kind: String, in app: XCUIApplication) {
        tapAndComplete("banner-react-\(kind)", in: app)
    }

    func send(_ kind: String, in app: XCUIApplication) {
        tapAndComplete("banner-relay-\(kind)", in: app)
    }

    private func tapAndComplete(_ identifier: String, in app: XCUIApplication) {
        let before = Int(element("banner-relay-completed", in: app).label) ?? 0
        app.buttons[identifier].tap()
        wait(element("banner-relay-completed", in: app), label: "\(before + 1)")
        wait(element("banner-relay-state", in: app), label: "complete")
    }

    func openConversation(_ id: String, name: String, in app: XCUIApplication) {
        let row = app.buttons["chat-row-\(id)"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        wait(element("conversation-title", in: app), label: name)
    }

    func assertBanner(_ app: XCUIApplication, body: String) {
        let open = app.buttons["in-app-banner-open"]
        XCTAssertTrue(open.waitForExistence(timeout: 5), "no banner for the reaction")
        XCTAssertEqual(open.label, "Open Mara Okafor")
        XCTAssertEqual(open.value as? String, body)
    }

    func element(_ id: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    func wait(_ target: XCUIElement, label: String) {
        let signal = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", label), object: target)
        guard XCTWaiter.wait(for: [signal], timeout: 15) != .completed else { return }
        let observed = target.exists ? target.label : "<missing>"
        let failure = launched.map { element("banner-relay-failure", in: $0).label } ?? ""
        XCTFail("label never became '\(label)'; observed '\(observed)'; relay failure '\(failure)'")
    }

    func attachScreen(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
