import XCTest

/// MSGR-4.19-IOS: the post-registration onboarding, driven on a simulator over the DEBUG-only seeded launch
/// (`-msgr-ui-test-keychain registered`). `-msgr-ui-test-onboarding pending` leaves the throwaway store as a new
/// registration has it (no username, onboarding unfinished); `pending-with-username` stores a username only. The
/// username service is the UI-test stub: `taken` has no free number, any other nickname reserves `nickname.42`, so
/// availability is stubbed both ways and nothing reaches a server.
final class OnboardingUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    // MARK: - AC1

    @MainActor
    func testANewAccountWithoutAUsernameSeesTheUsernameEntryFirst() {
        let app = Self.app(onboarding: "pending")
        app.launch()

        XCTAssertTrue(
            app.textFields["onboarding-username-field"].waitForExistence(timeout: 15),
            "the username entry was not the first screen"
        )
        XCTAssertEqual(app.staticTexts["onboarding-step-username"].label, "Pick a username")
        XCTAssertEqual(app.staticTexts["onboarding-progress"].label.lowercased(), "step 1 of 3")
        XCTAssertFalse(app.tabBars.firstMatch.exists, "the tabs showed with onboarding outstanding")
        XCTAssertFalse(app.buttons["onboarding-skip"].exists, "the username step offers Skip")
        XCTAssertFalse(app.buttons["onboarding-back"].exists, "the username step offers Back")
    }

    // MARK: - AC2

    @MainActor
    func testAnAccountWithAUsernameLandsOnTheTabsWithNoOnboarding() {
        let app = Self.app(onboarding: "pending-with-username")
        app.launch()

        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 15), "the tabs never appeared")
        XCTAssertTrue(app.staticTexts["title-chats"].waitForExistence(timeout: 5))
        XCTAssertFalse(Self.anyOnboarding(in: app).exists, "an onboarding screen showed for a set username")
    }

    /// The load-bearing default: a registered launch WITHOUT the onboarding argument is onboarded, so every other
    /// registered-launch suite still lands on the tabs.
    @MainActor
    func testARegisteredLaunchWithoutTheArgumentLandsOnTheTabs() {
        let app = XCUIApplication()
        app.launchArguments += ["-msgr-ui-test-keychain", "registered"]
        app.launch()

        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 15), "the tabs never appeared")
        XCTAssertFalse(Self.anyOnboarding(in: app).exists)
    }

    // MARK: - AC3

    @MainActor
    func testNextIsDisabledUntilAnAvailableUsernameIsEntered() {
        let app = Self.app(onboarding: "pending")
        app.launch()
        let field = app.textFields["onboarding-username-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 15))
        let next = app.buttons["onboarding-next"]
        XCTAssertTrue(next.exists)
        XCTAssertFalse(next.isEnabled, "Next is enabled on an empty field")
        XCTAssertGreaterThanOrEqual(next.frame.height, 44)

        field.tap()
        field.typeText("taken")
        XCTAssertTrue(
            app.staticTexts["onboarding-username-error"].waitForExistence(timeout: 10),
            "the unavailable answer was never shown"
        )
        XCTAssertFalse(next.isEnabled, "Next is enabled for an unavailable username")

        Self.clear(field)
        field.typeText("mara")
        XCTAssertTrue(Self.waitUntilEnabled(next), "an available username did not enable Next")
        XCTAssertTrue(app.staticTexts["onboarding-username-available"].exists)
        XCTAssertEqual(app.staticTexts["onboarding-username-suffix"].label, "Number .42")
    }

    // MARK: - AC4

    @MainActor
    func testSkippingProfileAndFindContactsCompletesOnboarding() {
        let app = Self.app(onboarding: "pending")
        app.launch()
        Self.completeUsername(in: app)

        XCTAssertTrue(app.staticTexts["onboarding-step-profile"].waitForExistence(timeout: 10), "no profile setup")
        let skip = app.buttons["onboarding-skip"]
        XCTAssertTrue(skip.exists, "profile setup has no Skip")
        XCTAssertGreaterThanOrEqual(skip.frame.height, 44)
        skip.tap()

        XCTAssertTrue(
            app.staticTexts["onboarding-step-find-contacts"].waitForExistence(timeout: 10),
            "no find contacts step"
        )
        XCTAssertTrue(app.buttons["onboarding-skip"].exists, "find contacts has no Skip")
        XCTAssertFalse(
            app.buttons["onboarding-next"].exists,
            "find contacts draws a primary Done beside its own Continue and Skip"
        )
        app.buttons["onboarding-skip"].tap()

        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 10), "skipping both did not land on the tabs")
        XCTAssertFalse(Self.anyOnboarding(in: app).exists)
    }

    /// The design's step labels, titles and back chevrons: profile setup and find contacts each go back one step.
    @MainActor
    func testProfileAndFindContactsShowTheirStepAndGoBack() {
        let app = Self.app(onboarding: "pending")
        app.launch()
        Self.completeUsername(in: app)

        let profileTitle = app.staticTexts["onboarding-step-profile"]
        XCTAssertTrue(profileTitle.waitForExistence(timeout: 10), "no profile setup")
        XCTAssertEqual(profileTitle.label, "Set up your profile")
        XCTAssertEqual(app.staticTexts["onboarding-progress"].label.lowercased(), "step 2 of 3")
        let back = app.buttons["onboarding-back"]
        XCTAssertTrue(back.exists, "profile setup has no Back")
        XCTAssertGreaterThanOrEqual(back.frame.height, 44)
        XCTAssertGreaterThanOrEqual(back.frame.width, 44)
        app.buttons["onboarding-skip"].tap()

        let contactsTitle = app.staticTexts["onboarding-step-find-contacts"]
        XCTAssertTrue(contactsTitle.waitForExistence(timeout: 10), "no find contacts step")
        XCTAssertEqual(contactsTitle.label, "Find people you know")
        XCTAssertEqual(app.staticTexts["onboarding-progress"].label.lowercased(), "step 3 of 3")
        XCTAssertTrue(app.buttons["onboarding-back"].exists, "find contacts has no Back")
        app.buttons["onboarding-back"].tap()
        XCTAssertTrue(profileTitle.waitForExistence(timeout: 10), "Back from find contacts did not show profile setup")

        app.buttons["onboarding-back"].tap()
        XCTAssertTrue(
            app.staticTexts["onboarding-step-username"].waitForExistence(timeout: 10),
            "Back from profile setup did not show the username step"
        )
        XCTAssertFalse(app.tabBars.firstMatch.exists, "going back finished onboarding")
    }

    // MARK: - AC5

    @MainActor
    func testACompletedOnboardingIsNotShownAfterARelaunch() {
        let store = UUID().uuidString
        let app = Self.app(onboarding: "pending", store: store)
        app.launch()
        Self.completeUsername(in: app)
        XCTAssertTrue(app.buttons["onboarding-skip"].waitForExistence(timeout: 10))
        app.buttons["onboarding-skip"].tap()
        XCTAssertTrue(app.staticTexts["onboarding-step-find-contacts"].waitForExistence(timeout: 10))
        app.buttons["onboarding-skip"].tap()
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 10))

        app.terminate()
        // The same pinned store reopens unseeded: only what the first launch persisted decides the route.
        let relaunched = Self.app(onboarding: "pending", store: store)
        relaunched.launch()

        XCTAssertTrue(
            relaunched.tabBars.firstMatch.waitForExistence(timeout: 15),
            "the relaunch did not go to the tabs"
        )
        XCTAssertFalse(Self.anyOnboarding(in: relaunched).exists, "onboarding showed again after a relaunch")
    }

    // MARK: - Helpers

    @MainActor
    private static func app(onboarding: String, store: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-msgr-ui-test-keychain", "registered", "-msgr-ui-test-onboarding", onboarding]
        if let store {
            app.launchArguments += ["-msgr-ui-test-store", store]
        }
        return app
    }

    /// Enters an available username and taps Next.
    @MainActor
    private static func completeUsername(in app: XCUIApplication) {
        let field = app.textFields["onboarding-username-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 15), "no username entry")
        field.tap()
        field.typeText("mara")
        let next = app.buttons["onboarding-next"]
        XCTAssertTrue(waitUntilEnabled(next), "an available username did not enable Next")
        next.tap()
    }

    @MainActor
    private static func anyOnboarding(in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "onboarding-"))
            .firstMatch
    }

    @MainActor
    private static func clear(_ field: XCUIElement) {
        guard let text = field.value as? String, !text.isEmpty else { return }
        field.tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: text.count))
    }

    /// Waits on the element's own enabled state (a predicate expectation, never a fixed sleep).
    @MainActor
    private static func waitUntilEnabled(_ element: XCUIElement, timeout: TimeInterval = 10) -> Bool {
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: element)
        return XCTWaiter().wait(for: [enabled], timeout: timeout) == .completed
    }
}
