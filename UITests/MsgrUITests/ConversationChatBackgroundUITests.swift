import XCTest

/// MSGR-29.2-IOS: Change chat background on the conversation screen. `-msgr-ui-test-chat-background-pick` makes the
/// flow's Choose photo pick a fixture photo (XCUITest cannot drive the out-of-process photo picker) and gives the
/// conversation the storage-backed UI-test messaging, so the pick is stripped and stored in the throwaway encrypted
/// store exactly like a live one. Every assertion waits on the element's own state, bounded by `UIWait`; the
/// background is asserted by its measured frame against the message list it lies behind, never by pixels.
final class ConversationChatBackgroundUITests: XCTestCase {
    private static let messageID = "mara-okafor-1402"
    private static let pick = "-msgr-ui-test-chat-background-pick"
    private static let image = "conversation-background-image"
    private static let choose = "chat-background-choose-photo"
    private static let remove = "chat-background-remove"

    override func setUp() {
        continueAfterFailure = false
    }

    // MARK: - AC1

    /// A press held on the background beside a bubble opens the flow; a press held on the bubble still opens its
    /// message actions and not the flow.
    @MainActor
    func testBackgroundLongPressPresentsOptionAndBubbleLongPressKeepsMessageActions() {
        let app = launch()
        defer { app.terminate() }
        openMara(in: app)

        pressBackgroundBesideBubble(in: app)
        waitFor(Self.choose, in: app, hittable: true, "the background press opens Change chat background")
        app.cancelDialog()
        waitForAbsence(Self.choose, in: app, "Cancel closes the flow")

        waitFor("message-body-\(Self.messageID)", in: app, hittable: true, "the bubble").press(forDuration: 1)
        waitFor("message-menu-reply", in: app, hittable: true, "the bubble press opens its message actions")
        XCTAssertFalse(element(Self.choose, in: app).exists, "a bubble press opened the background option")
    }

    // MARK: - AC2

    @MainActor
    func testOverflowEntryOpensThePickerAndThePhotoBecomesTheBackground() {
        let app = launch()
        defer { app.terminate() }
        openMara(in: app)
        XCTAssertFalse(element(Self.image, in: app).exists, "a new conversation drew a photo background")

        applyBackgroundFromOverflow(in: app)

        assertBackgroundCoversTheList(in: app, "the chosen photo renders as the background")
    }

    // MARK: - AC3

    @MainActor
    func testABackgroundBelongsToItsConversationOnly() {
        let app = launch(extra: ["-msgr-ui-test-scroll"])
        defer { app.terminate() }
        openMara(in: app, waitForBubble: false)
        applyBackgroundFromOverflow(in: app)
        assertBackgroundCoversTheList(in: app, "the photo in the first conversation")

        goBackToChats(in: app)
        waitFor("chat-row-scroll-other", in: app, hittable: true, "the second conversation's row").tap()
        waitForTitle("Scroll Other", in: app)
        waitForAbsence(Self.image, in: app, "the second conversation shows the default background")

        goBackToChats(in: app)
        openMara(in: app, waitForBubble: false)
        assertBackgroundCoversTheList(in: app, "the first conversation keeps its photo")
    }

    // MARK: - AC4

    @MainActor
    func testTheBackgroundSurvivesAKillAndRelaunch() {
        let app = launch(extra: ["-msgr-ui-test-store", UUID().uuidString])
        defer { app.terminate() }
        openMara(in: app)
        applyBackgroundFromOverflow(in: app)
        assertBackgroundCoversTheList(in: app, "the photo before the kill")

        app.terminate()
        MsgrLaunch.relaunch(app)

        openMara(in: app)
        assertBackgroundCoversTheList(in: app, "the persisted photo is reloaded after the relaunch")
    }

    // MARK: - AC5

    @MainActor
    func testRemoveRestoresTheDefaultBackground() {
        let app = launch()
        defer { app.terminate() }
        openMara(in: app)
        openFlowFromOverflow(in: app)
        XCTAssertFalse(element(Self.remove, in: app).exists, "Remove photo offered with no photo set")
        waitFor(Self.choose, in: app, hittable: true, "Choose photo").tap()
        assertBackgroundCoversTheList(in: app, "the photo before Remove")

        pressBackgroundBesideBubble(in: app)
        waitFor(Self.remove, in: app, hittable: true, "Remove photo, offered once a photo is set").tap()

        waitForAbsence(Self.image, in: app, "Remove restores the default background")
        waitFor("conversation-messages", in: app, "the message list stays on screen")
    }

    // MARK: - Steps

    @MainActor
    private func launch(extra: [String] = []) -> XCUIApplication {
        MsgrLaunch.app(
            arguments: ["-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "conversation", Self.pick]
                + extra
        )
    }

    @MainActor
    private func openMara(in app: XCUIApplication, waitForBubble: Bool = true) {
        waitFor("chat-row-mara-okafor", in: app, hittable: true, "Mara's chat row").tap()
        waitFor("conversation-title", in: app, "the conversation")
        if waitForBubble {
            waitFor("message-body-\(Self.messageID)", in: app, hittable: true, "the fixture bubble")
        }
    }

    @MainActor
    private func goBackToChats(in app: XCUIApplication) {
        waitFor("conversation-back", in: app, hittable: true, "Back to chats").tap()
        waitForAbsence("conversation-title", in: app, "the chat list")
    }

    @MainActor
    private func waitForTitle(_ title: String, in app: XCUIApplication) {
        let titled = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND label == %@", title),
            object: element("conversation-title", in: app)
        )
        assertCompleted([titled], in: app, "the conversation titled \(title)")
    }

    /// Holds a press in the list beside the fixture bubble, on the side its row leaves empty: the background, not the
    /// bubble.
    @MainActor
    private func pressBackgroundBesideBubble(in app: XCUIApplication) {
        let list = waitFor("conversation-messages", in: app, "the message list").frame
        let bubble = waitFor("message-bubble-\(Self.messageID)", in: app, hittable: true, "the fixture bubble").frame
        let leading = bubble.minX - list.minX
        let trailing = list.maxX - bubble.maxX
        let x = leading > trailing ? list.minX + leading / 2 : bubble.maxX + trailing / 2
        XCTAssertGreaterThan(max(leading, trailing), 44, "the bubble's row leaves no background beside it")
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: x, dy: bubble.midY))
            .press(forDuration: 1)
    }

    @MainActor
    private func openFlowFromOverflow(in app: XCUIApplication) {
        // The Menu's own control shares this element's frame, so XCUITest resolves the hit point to that inner button
        // and never reports the identified one hittable; a press at its centre is the press a finger makes.
        waitFor("conversation-more", in: app, "the More menu")
            .coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .tap()
        let entry = app.buttons.matching(
            NSPredicate(
                format: "identifier == %@ OR label == %@",
                "conversation-menu-change-background",
                "Change chat background"
            )
        ).firstMatch
        let shown = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND hittable == true"),
            object: entry
        )
        assertCompleted([shown], in: app, "the More menu offers Change chat background")
        entry.tap()
        waitFor(Self.choose, in: app, hittable: true, "the overflow entry opens the flow")
    }

    @MainActor
    private func applyBackgroundFromOverflow(in app: XCUIApplication) {
        openFlowFromOverflow(in: app)
        element(Self.choose, in: app).tap()
    }

    /// The photo is on screen and lies behind the whole message list: its frame matches the list's, so it is the
    /// list's background rather than an element somewhere on the screen.
    @MainActor
    private func assertBackgroundCoversTheList(in app: XCUIApplication, _ context: String) {
        let image = waitFor(Self.image, in: app, context)
        let list = waitFor("conversation-messages", in: app, "the message list").frame
        let frame = image.frame
        XCTAssertGreaterThan(list.width * list.height, 0, "\(context): the list has no area")
        let tolerance: CGFloat = 2
        XCTAssertEqual(frame.minX, list.minX, accuracy: tolerance, "\(context): left edge")
        XCTAssertEqual(frame.minY, list.minY, accuracy: tolerance, "\(context): top edge")
        XCTAssertEqual(frame.width, list.width, accuracy: tolerance, "\(context): width")
        XCTAssertEqual(frame.height, list.height, accuracy: tolerance, "\(context): height")
    }

    // MARK: - Waits

    @discardableResult
    @MainActor
    private func waitFor(
        _ identifier: String,
        in app: XCUIApplication,
        hittable: Bool = false,
        _ context: String
    ) -> XCUIElement {
        let target = element(identifier, in: app)
        let present = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: hittable ? "exists == true AND hittable == true" : "exists == true"),
            object: target
        )
        assertCompleted([present], in: app, context)
        return target
    }

    @MainActor
    private func waitForAbsence(_ identifier: String, in app: XCUIApplication, _ context: String) {
        let gone = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"),
            object: element(identifier, in: app)
        )
        assertCompleted([gone], in: app, context)
    }

    @MainActor
    private func assertCompleted(_ expectations: [XCTestExpectation], in app: XCUIApplication, _ context: String) {
        let result = XCTWaiter.wait(for: expectations, timeout: UIWait.standard)
        if result != .completed {
            let tree = XCTAttachment(string: app.debugDescription)
            tree.name = "chat-background-\(context)-accessibility-tree"
            tree.lifetime = .keepAlways
            add(tree)
            let screenshot = XCTAttachment(screenshot: app.screenshot())
            screenshot.name = "chat-background-\(context)-failure"
            screenshot.lifetime = .keepAlways
            add(screenshot)
        }
        XCTAssertEqual(result, .completed, context)
    }

    @MainActor
    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }
}
