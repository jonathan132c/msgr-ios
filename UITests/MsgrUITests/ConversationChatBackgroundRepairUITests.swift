import XCTest

/// MSGR-29.3-IOS: a picked background photo is applied without a failure, and a genuine failure's line under the header
/// is dismissed by its own button and leaves the background flow usable.
///
/// `-msgr-ui-test-chat-background-library` keeps the REAL system photo picker (the production PhotosPicker import, the
/// stage the fixture launch skips) over the storage-backed messaging, which strips and stores the photo exactly like
/// the live path and exposes the `conversation-background-image` marker once the stored photo is drawn.
/// `-msgr-ui-test-chat-background-outcome fail` makes the next background write throw once. Every assertion waits on
/// the element's own state, bounded by `UIWait`.
final class ConversationChatBackgroundRepairUITests: XCTestCase {
    private static let image = "conversation-background-image"
    private static let failed = "conversation-chat-background-failed"
    private static let dismiss = "conversation-chat-background-failed-dismiss"

    override func setUp() {
        continueAfterFailure = false
    }

    // MARK: - AC1

    #if targetEnvironment(simulator)
        /// The simulator's sample library photos stand in for the user's library: the first one is chosen in the real
        /// picker, and the stored photo must become the background with no failure line.
        @MainActor
        func testPickingALibraryPhotoThroughTheRealPickerAppliesItWithoutFailure() {
            let app = launch(["-msgr-ui-test-chat-background-library"])
            defer { app.terminate() }
            openMara(in: app)

            openPickerFromOverflow(in: app)
            waitFor("chat-background-photo-picker", in: app, "the system photo picker")
            let photo = app.images.matching(NSPredicate(format: "label BEGINSWITH %@", "Photo")).firstMatch
            let listed = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "exists == true AND hittable == true"),
                object: photo
            )
            assertCompleted([listed], "the picker lists a library photo")
            photo.tap()

            let applied = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "exists == true"),
                object: element(Self.image, in: app)
            )
            let outcome = XCTWaiter.wait(for: [applied], timeout: UIWait.standard)
            let failureShown = element(Self.failed, in: app).exists
            XCTAssertEqual(
                outcome,
                .completed,
                "the picked library photo never became the background (failure line shown: \(failureShown))"
            )
            XCTAssertFalse(failureShown, "a valid library photo showed the failure line")
        }
    #endif

    // MARK: - AC2

    @MainActor
    func testAFailedBackgroundChangeIsDismissedByItsButtonAndSettingsRemainUsable() {
        let app = launch([
            "-msgr-ui-test-chat-background-pick",
            "-msgr-ui-test-chat-background-outcome", "fail",
        ])
        defer { app.terminate() }
        openMara(in: app)

        applyFixtureFromOverflow(in: app)
        waitFor(Self.failed, in: app, "the injected write failure is shown under the header")
        let button = waitFor(Self.dismiss, in: app, hittable: true, "the failure line's dismiss button")
        XCTAssertGreaterThanOrEqual(button.frame.width, 44, "the dismiss button is under the 44 pt target")
        XCTAssertGreaterThanOrEqual(button.frame.height, 44, "the dismiss button is under the 44 pt target")
        button.tap()
        waitForAbsence(Self.failed, in: app, "the dismiss button clears the failure line")

        // The dismissed failure is not presented again by the next screen of the conversation.
        waitFor("conversation-back", in: app, hittable: true, "Back to chats").tap()
        waitForAbsence("conversation-title", in: app, "the chat list")
        openMara(in: app)
        XCTAssertFalse(element(Self.failed, in: app).exists, "the dismissed failure came back on reopening")

        // The flow still works: the next pick is stored and drawn.
        applyFixtureFromOverflow(in: app)
        waitFor(Self.image, in: app, "a pick after the dismissal becomes the background")
        XCTAssertFalse(element(Self.failed, in: app).exists, "the successful pick showed the failure line")
    }
}

@MainActor
private extension ConversationChatBackgroundRepairUITests {
    func launch(_ extra: [String]) -> XCUIApplication {
        MsgrLaunch.app(
            arguments: ["-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "conversation"] + extra
        )
    }

    func openMara(in app: XCUIApplication) {
        waitFor("chat-row-mara-okafor", in: app, hittable: true, "Mara's chat row").tap()
        waitFor("conversation-title", in: app, "the conversation")
    }

    func openPickerFromOverflow(in app: XCUIApplication) {
        // As in ConversationChatBackgroundUITests: the Menu's inner control shares the identified element's frame.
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

    func applyFixtureFromOverflow(in app: XCUIApplication) {
        openPickerFromOverflow(in: app)
        waitFor("chat-background-picker-fixture", in: app, hittable: true, "the fixture picker opens").tap()
    }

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
