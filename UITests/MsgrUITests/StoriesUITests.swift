import XCTest

/// MSGR-23.3-IOS: the artboard over a real encrypted store and the production observation/privacy paths.
final class StoriesUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testSeededSectionsMetadataAndAccessibility() {
        let app = openStories()
        let labels = [
            "View Mara Okafor’s story, 3 updates · 2 h ago",
            "View Tenants Union’s story, Group story · 4 h ago",
            "View Jonas Reyes’s story, 1 update · 7 h ago",
            "View Dad’s story, 1 update · 9 h ago",
            "View Priya Lal’s story, 2 updates · 20 h ago",
        ]
        var previousY: CGFloat = 0
        for label in labels {
            // MSGR-23.12-IOS: a row is a button now (it opens the story viewer).
            let row = app.buttons.matching(NSPredicate(format: "label == %@", label)).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: UIWait.standard), label)
            XCTAssertGreaterThan(row.frame.minY, previousY, label)
            previousY = row.frame.minY
            XCTAssertFalse(row.isSelected)
        }
        let fresh = app.staticTexts["stories-section-new"]
        let viewed = app.staticTexts["stories-section-viewed"]
        XCTAssertLessThan(fresh.frame.minY, app.buttons.matching(
            NSPredicate(format: "label == %@", labels[0])
        ).firstMatch.frame.minY)
        XCTAssertGreaterThan(viewed.frame.minY, app.buttons.matching(
            NSPredicate(format: "label == %@", labels[2])
        ).firstMatch.frame.minY)
        XCTAssertLessThan(viewed.frame.minY, app.buttons.matching(
            NSPredicate(format: "label == %@", labels[3])
        ).firstMatch.frame.minY)
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "story-ring").count, 0)
    }

    @MainActor
    func testChromeAndMeasuredTapTargets() {
        let app = openStories()
        for id in ["title-stories", "stories-my-title", "stories-my-subtitle", "stories-encryption-footer"] {
            XCTAssertTrue(app.staticTexts[id].waitForExistence(timeout: UIWait.standard), id)
        }
        XCTAssertEqual(app.staticTexts["stories-my-title"].label, "My story")
        XCTAssertEqual(app.staticTexts["stories-my-subtitle"].label, "Tap to add · seen by people in your chats")
        XCTAssertEqual(
            app.staticTexts["stories-encryption-footer"].label,
            "Stories are end-to-end encrypted and disappear after 24 hours."
        )
        // MSGR-23.14-IOS: New text story and the My story card open the composer; New photo story stays disabled until
        // the photo-and-video piece enables it (the regression guard against a dormant control shipping live).
        for (label, enabled) in [("New text story", true), ("New photo story", false)] {
            let button = app.buttons[label]
            XCTAssertTrue(button.waitForExistence(timeout: UIWait.standard))
            let laidOut = NSPredicate { _, _ in button.frame.width >= 44 && button.frame.height >= 44 }
            expectation(for: laidOut, evaluatedWith: button)
            waitForExpectations(timeout: UIWait.standard)
            XCTAssertEqual(button.isEnabled, enabled, label)
        }
        XCTAssertTrue(app.buttons["stories-my-card"].isEnabled)
    }

    @MainActor
    func testLoadingWaitsForASnapshotWithoutShowingEmptyCopy() {
        let app = openStories(state: "loading")
        let loading = app.descendants(matching: .any).matching(identifier: "stories-loading").firstMatch
        XCTAssertTrue(loading.waitForExistence(timeout: UIWait.standard))
        XCTAssertFalse(app.staticTexts["stories-empty"].exists)
        XCTAssertFalse(app.staticTexts["stories-load-failed"].exists)
        XCTAssertFalse(app.staticTexts["stories-section-new"].exists)

        app.buttons["stories-probe-resume"].tap()
        XCTAssertTrue(maraRow(in: app).waitForExistence(timeout: UIWait.standard))
        XCTAssertFalse(loading.exists)
    }

    @MainActor
    func testFailedInitialReadShowsErrorAndRetryLoadsStories() {
        let app = openStories(state: "initial-failure")
        assertFailureAndRetry(in: app)
    }

    @MainActor
    func testLiveObservationFailureReplacesStaleRowsAndRetryLoadsStories() {
        let app = openStories(state: "observation-failure")
        XCTAssertTrue(maraRow(in: app).waitForExistence(timeout: UIWait.standard))
        app.buttons["stories-probe-fail"].tap()
        assertFailureAndRetry(in: app)
    }

    @MainActor
    func testDisablingClearsRejectsAndRestoresEmptyTab() {
        let app = openStories()
        app.tabBars.buttons["tab-settings"].tap()
        toggleStoriesFromSettings(in: app)
        waitForTabCount(3, in: app)
        XCTAssertEqual(app.tabBars.buttons.allElementsBoundByIndex.map(\.label), ["Chats", "Calls", "Settings"])
        let count = app.staticTexts["stories-probe-count"]
        expectation(for: NSPredicate(format: "label == '0'"), evaluatedWith: count)
        waitForExpectations(timeout: UIWait.standard)
        app.buttons["stories-probe-deliver"].tap()
        let receipt = app.staticTexts["stories-probe-receipt"]
        expectation(for: NSPredicate(format: "label == 'committed'"), evaluatedWith: receipt)
        waitForExpectations(timeout: UIWait.standard)
        XCTAssertEqual(count.label, "0")
        toggleStoriesFromSettings(in: app)
        waitForTabCount(4, in: app)
        app.tabBars.buttons["tab-stories"].tap()
        XCTAssertTrue(app.staticTexts["stories-empty"].waitForExistence(timeout: UIWait.standard))
    }

    @MainActor
    func testDisabledChoiceSurvivesRelaunchWithoutReseeding() {
        let app = openStories(store: UUID().uuidString)
        app.tabBars.buttons["tab-settings"].tap()
        toggleStoriesFromSettings(in: app)
        waitForTabCount(3, in: app)
        MsgrLaunch.relaunch(app)
        XCTAssertTrue(app.staticTexts["title-chats"].waitForExistence(timeout: UIWait.standard))
        waitForTabCount(3, in: app)
        XCTAssertFalse(app.tabBars.buttons["tab-stories"].exists)
    }

    @MainActor
    private func openStories(store: String? = nil, state: String? = nil) -> XCUIApplication {
        var arguments = ["-msgr-ui-test-keychain", "registered", "-msgr-ui-test-stories"]
        if let store {
            arguments += ["-msgr-ui-test-store", store]
        }
        if let state {
            arguments += ["-msgr-ui-test-stories-state", state]
        }
        let app = MsgrLaunch.app(arguments: arguments)
        XCTAssertTrue(app.staticTexts["title-chats"].waitForExistence(timeout: UIWait.standard))
        app.tabBars.buttons["tab-stories"].tap()
        XCTAssertTrue(app.staticTexts["title-stories"].waitForExistence(timeout: UIWait.standard))
        return app
    }

    @MainActor
    private func maraRow(in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(
            format: "label == %@", "View Mara Okafor’s story, 3 updates · 2 h ago"
        )).firstMatch
    }

    @MainActor
    private func assertFailureAndRetry(in app: XCUIApplication) {
        let error = app.staticTexts["stories-load-failed"]
        XCTAssertTrue(error.waitForExistence(timeout: UIWait.standard))
        XCTAssertEqual(error.label, "Stories could not be loaded.")
        XCTAssertFalse(app.staticTexts["stories-empty"].exists)
        XCTAssertFalse(app.staticTexts["stories-section-new"].exists)
        XCTAssertFalse(maraRow(in: app).exists)
        let retry = app.buttons["stories-retry"]
        XCTAssertTrue(retry.waitForExistence(timeout: UIWait.standard))
        let laidOut = NSPredicate { _, _ in retry.frame.width >= 44 && retry.frame.height >= 44 }
        expectation(for: laidOut, evaluatedWith: retry)
        waitForExpectations(timeout: UIWait.standard)
        retry.tap()
        XCTAssertTrue(maraRow(in: app).waitForExistence(timeout: UIWait.standard))
        XCTAssertFalse(error.exists)
        XCTAssertFalse(app.staticTexts["stories-empty"].exists)
    }

    /// From the Settings root: flips Privacy's Stories switch, checks the Privacy screen survived the tab set changing
    /// under it, then goes Back to Settings — pushed screens hide the tab bar, so the tabs are read from there.
    @MainActor
    private func toggleStoriesFromSettings(in app: XCUIApplication) {
        app.buttons["settings-row-privacy"].tap()
        let toggle = app.switches["privacy-row-stories"]
        XCTAssertTrue(toggle.waitForExistence(timeout: UIWait.standard))
        if !toggle.isHittable {
            app.swipeUp()
        }
        let wasOn = toggle.value as? String
        toggle.tap()
        expectation(for: NSPredicate(format: "value != %@", wasOn ?? ""), evaluatedWith: toggle)
        waitForExpectations(timeout: UIWait.standard)
        app.buttons["privacy-back"].tap()
        XCTAssertTrue(app.staticTexts["title-settings"].waitForExistence(timeout: UIWait.standard))
    }

    @MainActor
    private func waitForTabCount(_ count: Int, in app: XCUIApplication) {
        expectation(for: NSPredicate { _, _ in app.tabBars.buttons.count == count }, evaluatedWith: app)
        waitForExpectations(timeout: UIWait.standard)
    }
}
