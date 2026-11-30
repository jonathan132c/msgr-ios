import XCTest

/// MSGR-29.2-IOS: Change chat background on the conversation screen. `-msgr-ui-test-chat-background-pick` makes the
/// picker offer a selectable fixture photo (XCUITest cannot choose a system-library asset) and gives the
/// conversation the storage-backed UI-test messaging, so the pick is stripped and stored in the throwaway encrypted
/// store exactly like a live one. Every assertion waits on the element's own state, bounded by `UIWait`; the
/// overflow test samples the visible fixture gradient in the uncovered margins of the list.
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

    @MainActor
    func testBackgroundLongPressInTheTransparentBubbleCornerPresentsOption() {
        let app = launch()
        defer { app.terminate() }
        openMara(in: app)

        let bubble = waitFor("message-bubble-\(Self.messageID)", in: app, hittable: true, "the fixture bubble").frame
        // Two points inside both edges is in the bubble's rectangular frame but outside its rounded lower corner.
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: bubble.minX + 2, dy: bubble.maxY - 2))
            .press(forDuration: 1)
        waitFor(Self.choose, in: app, hittable: true, "the transparent bubble corner opens Change chat background")
    }

    @MainActor
    func testAHoldThatStartsInsideTheBubbleAndDriftsIntoTheGutterDoesNotOpenBackgroundOptions() {
        let app = launch()
        defer { app.terminate() }
        openMara(in: app)

        let bubble = waitFor("message-bubble-\(Self.messageID)", in: app, hittable: true, "the fixture bubble").frame
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let start = origin.withOffset(CGVector(dx: bubble.minX + 4, dy: bubble.midY))
        let gutter = origin.withOffset(CGVector(dx: bubble.minX - 3, dy: bubble.midY))
        start.press(forDuration: 0.05, thenDragTo: gutter, withVelocity: .slow, thenHoldForDuration: 1)
        XCTAssertFalse(element(Self.choose, in: app).waitForExistence(timeout: 1))
    }

    /// In a short chat the rows fill only part of the list (above them on iOS 18+, where short content is
    /// bottom-aligned; below them on iOS 17): a press held in that empty stretch, far from every row, opens the flow.
    @MainActor
    func testBackgroundLongPressAwayFromTheRowsOfAShortChatPresentsOption() throws {
        let app = launch()
        defer { app.terminate() }
        openMara(in: app)

        try pressBackgroundAwayFromRows(in: app)
        waitFor(Self.choose, in: app, hittable: true, "a press in the short chat's empty background opens the flow")
    }

    @MainActor
    func testBackgroundDragDismissesKeyboardAndScrollsIntoHistory() throws {
        let screen = ConversationScrollingScreen.open()
        defer { screen.app.terminate() }
        screen.showKeyboard()
        let keyboardUp = screen.settled("before a background drag with the keyboard up")

        // Start both drags in the trailing half of the list's 16 pt side padding, clear of every bubble.
        screen.drag(
            x: keyboardUp.list.maxX - 8,
            from: screen.dragStartY(keyboardUp),
            to: keyboardUp.window.maxY - 60,
            hold: 0
        )
        XCTAssertTrue(screen.waitForKeyboardHidden(), "the background drag left the keyboard up")
        let before = screen.settled("after dismissing the keyboard from the background")
        let oldest = try XCTUnwrap(before.visible.keys.min())
        let list = before.list
        screen.drag(
            x: list.maxX - 8,
            from: list.minY + list.height * 0.2,
            to: list.minY + list.height * 0.9,
            hold: 0.3
        )

        if case let .failure(last) = screen.waitForLayout(timeout: UIWait.standard, until: { layout in
            layout.visible.keys.contains { $0 < oldest }
        }) {
            XCTFail("the drag on uncovered background never reached older messages: \(last)")
        }
        XCTAssertFalse(element(Self.choose, in: screen.app).exists, "dragging opened the background option")
    }

    // MARK: - AC2

    #if targetEnvironment(simulator)
        @MainActor
        func testOverflowEntryPresentsTheSystemPhotoPicker() {
            let app = launch(useFixturePhoto: false)
            defer { app.terminate() }
            openMara(in: app)

            openPickerFromOverflow(in: app)

            waitFor("chat-background-photo-picker", in: app, "the overflow entry presents the system photo picker")
        }
    #endif

    @MainActor
    func testOverflowEntryOpensThePickerAndThePhotoBecomesTheBackground() throws {
        let app = launch()
        defer { app.terminate() }
        AppearanceScreen.turnOffBlockScreenshots(in: app)
        AppearanceScreen.showChats(in: app)
        openMara(in: app)
        XCTAssertFalse(element(Self.image, in: app).exists, "a new conversation drew a photo background")

        applyBackgroundFromOverflow(in: app)

        assertBackgroundCoversTheList(in: app, "the chosen photo renders as the background")
        let list = element("conversation-messages", in: app).frame
        let screen = try XCTUnwrap(CallScreenshot(XCUIScreen.main.screenshot().image))
        let left = try XCTUnwrap(screen.pixel(at: CGPoint(x: list.minX + 5, y: list.midY)))
        let right = try XCTUnwrap(screen.pixel(at: CGPoint(x: list.maxX - 5, y: list.midY)))
        // UITestFixtureMedia.photo has a rising red gradient and constant green and blue.
        for pixel in [left, right] {
            XCTAssertEqual(Double(pixel[1]), 153, accuracy: 20)
            XCTAssertEqual(Double(pixel[2]), 102, accuracy: 20)
        }
        XCTAssertGreaterThan(right[0] - left[0], 40, "the list margins should show opposite sides of the fixture")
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
    func testRemoveFromTheOverflowPickerRestoresTheDefaultBackground() {
        let app = launch()
        defer { app.terminate() }
        openMara(in: app)
        applyBackgroundFromOverflow(in: app)
        assertBackgroundCoversTheList(in: app, "the photo before Remove")

        openPickerFromOverflow(in: app)
        let remove = waitFor(Self.remove, in: app, hittable: true, "Remove photo in the picker")
        XCTAssertGreaterThanOrEqual(remove.frame.height, 44)
        XCTAssertGreaterThanOrEqual(app.buttons["Cancel"].firstMatch.frame.height, 44)
        remove.tap()

        waitForAbsence(Self.image, in: app, "the picker restores the default background")
    }

    @MainActor
    func testRemoveRestoresTheDefaultBackground() {
        let app = launch()
        defer { app.terminate() }
        openMara(in: app)
        pressBackgroundBesideBubble(in: app)
        waitFor(Self.choose, in: app, hittable: true, "background options")
        XCTAssertFalse(element(Self.remove, in: app).exists, "Remove photo offered with no photo set")
        waitFor(Self.choose, in: app, hittable: true, "Choose photo").tap()
        selectFixturePhoto(in: app)
        assertBackgroundCoversTheList(in: app, "the photo before Remove")

        pressBackgroundBesideBubble(in: app)
        waitFor(Self.remove, in: app, hittable: true, "Remove photo, offered once a photo is set").tap()

        waitForAbsence(Self.image, in: app, "Remove restores the default background")
        waitFor("conversation-messages", in: app, "the message list stays on screen")
    }
}

@MainActor
private extension ConversationChatBackgroundUITests {
    func launch(useFixturePhoto: Bool = true, extra: [String] = []) -> XCUIApplication {
        MsgrLaunch.app(
            arguments: ["-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "conversation"]
                + (useFixturePhoto ? [Self.pick] : []) + extra
        )
    }

    func openMara(in app: XCUIApplication, waitForBubble: Bool = true) {
        waitFor("chat-row-mara-okafor", in: app, hittable: true, "Mara's chat row").tap()
        waitFor("conversation-title", in: app, "the conversation")
        if waitForBubble {
            waitFor("message-body-\(Self.messageID)", in: app, hittable: true, "the fixture bubble")
        }
    }

    func goBackToChats(in app: XCUIApplication) {
        waitFor("conversation-back", in: app, hittable: true, "Back to chats").tap()
        waitForAbsence("conversation-title", in: app, "the chat list")
    }

    func waitForTitle(_ title: String, in app: XCUIApplication) {
        let titled = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND label == %@", title),
            object: element("conversation-title", in: app)
        )
        assertCompleted([titled], "the conversation titled \(title)")
    }

    /// Holds a press in the list beside the fixture bubble, on the side its row leaves empty: the background, not the
    /// bubble.
    func pressBackgroundBesideBubble(in app: XCUIApplication) {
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

    /// Holds a press in the middle of the list's stretch that no row reaches — above the rows or below them, whichever
    /// is larger — so the press lands on the background only.
    func pressBackgroundAwayFromRows(in app: XCUIApplication) throws {
        let snapshot = try XCTUnwrap(ConversationTree.messageList(in: app))
        let list = snapshot.frame
        let rows = ConversationTree.nodes(snapshot)
            .filter { $0.identifier.hasPrefix("message-") || $0.identifier == "conversation-typing" }
            .map(\.frame)
            .filter { !$0.isEmpty && $0.intersects(list) }
        let top = try XCTUnwrap(rows.map(\.minY).min())
        let bottom = try XCTUnwrap(rows.map(\.maxY).max())
        let above = top - list.minY
        let below = list.maxY - bottom
        XCTAssertGreaterThan(max(above, below), 88, "the short chat's rows leave no empty background in the list")
        let y = above > below ? list.minY + above / 2 : bottom + below / 2
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: list.midX, dy: y))
            .press(forDuration: 1)
    }

    func applyBackgroundFromOverflow(in app: XCUIApplication) {
        openPickerFromOverflow(in: app)
        selectFixturePhoto(in: app)
    }

    func openPickerFromOverflow(in app: XCUIApplication) {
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
        assertCompleted([shown], "the More menu offers Change chat background")
        entry.tap()
    }

    func selectFixturePhoto(in app: XCUIApplication) {
        let fixture = waitFor("chat-background-picker-fixture", in: app, hittable: true, "the fixture picker opens")
        XCTAssertFalse(element("chat-background-photo-picker", in: app).exists, "Fixture mode exposed the library")
        fixture.tap()
    }

    /// The photo is on screen and lies behind the whole message list: its frame matches the list's, so it is the
    /// list's background rather than an element somewhere on the screen.
    func assertBackgroundCoversTheList(in app: XCUIApplication, _ context: String) {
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
    func waitFor(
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
        assertCompleted([present], context)
        return target
    }

    func waitForAbsence(_ identifier: String, in app: XCUIApplication, _ context: String) {
        let gone = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"),
            object: element(identifier, in: app)
        )
        assertCompleted([gone], context)
    }

    func assertCompleted(_ expectations: [XCTestExpectation], _ context: String) {
        let result = XCTWaiter.wait(for: expectations, timeout: UIWait.standard)
        XCTAssertEqual(result, .completed, context)
    }

    func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }
}
