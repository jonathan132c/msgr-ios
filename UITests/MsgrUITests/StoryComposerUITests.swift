import XCTest

/// MSGR-23.14-IOS: the text-story composer over the Stories fixture, opened from both entry points. Posting goes
/// through the DEBUG `UITestStoryPosts` recorder (a UI-test launch never reaches the network); the recorded payload is
/// read from the Stories probe (`stories-probe-posted`). Every wait returns as soon as its condition holds.
final class StoryComposerUITests: XCTestCase {
    private static let body = "Moving day is Sunday. Pizza for anyone with a dolly."

    override func setUp() {
        continueAfterFailure = false
    }

    // MARK: - AC5

    @MainActor
    func testBothEntryPointsOpenTheTextTabWithTheFullInventory() {
        let app = StoryComposerScreen.openStoriesTab()
        let screen = StoryComposerScreen(app: app)

        let newTextStory = app.buttons["New text story"]
        XCTAssertTrue(newTextStory.waitForExistence(timeout: UIWait.standard))
        XCTAssertTrue(newTextStory.isEnabled)
        newTextStory.tap()
        screen.expectInventory()
        screen.cancel.tap()
        screen.expectClosed()

        let card = app.buttons["stories-my-card"]
        XCTAssertTrue(card.isEnabled)
        card.tap()
        screen.expectInventory()
    }

    @MainActor
    func testAnHTTPLinkIsRefusedAndAnHTTPSLinkShowsAChipUnderTheText() {
        let screen = StoryComposerScreen.openComposer()

        screen.addLink("http://example.com")
        screen.expectLabel(screen.element("story-composer-link-error"), "Use an https link")
        XCTAssertFalse(screen.element("story-composer-link-chip").exists)

        screen.addLink("https://example.com")
        let chip = screen.element("story-composer-link-chip")
        XCTAssertTrue(chip.waitForExistence(timeout: UIWait.standard))
        XCTAssertFalse(screen.element("story-composer-link-error").exists)
        XCTAssertGreaterThanOrEqual(chip.frame.minY, screen.field.frame.maxY, "the chip sits under the text")
    }

    @MainActor
    func testSevenHundredAndOneTypedCharactersLeaveSevenHundred() {
        let screen = StoryComposerScreen.openComposer()

        screen.type(String(repeating: "a", count: 701))

        screen.expectFieldLength(700)
    }

    // MARK: - AC2

    @MainActor
    func testFontStyleCyclesBodyMonoDisplayAndOceanColoursTheCanvas() {
        let screen = StoryComposerScreen.openComposer()
        let font = screen.app.buttons["story-composer-font"]
        // MSGR-11.174-IOS: VoiceOver reads the readable names, never the wire ids (display / body / mono, hex).
        XCTAssertEqual(font.value as? String, "Display")

        var seen: [String] = []
        for expected in ["Body", "Mono", "Display"] {
            font.tap()
            screen.expectValue(font, expected)
            seen.append(font.value as? String ?? "")
        }
        XCTAssertEqual(seen, ["Body", "Mono", "Display"])

        screen.background("ocean").tap()
        screen.expectValue(screen.canvas, "Ocean")
        XCTAssertTrue(screen.background("ocean").isSelected)
        XCTAssertFalse(screen.background("moss").isSelected)
    }

    // MARK: - AC3 (the composer's halves)

    @MainActor
    func testAFailedPostKeepsTheComposerOpenWithItsContent() {
        let screen = StoryComposerScreen.openComposer(postOutcome: "fail")
        screen.app.buttons["story-composer-font"].tap()
        screen.background("ocean").tap()
        screen.type("Moving day")

        screen.post.tap()

        screen.expectLabel(screen.element("story-composer-error"), "Couldn't post. Check your connection.")
        XCTAssertTrue(screen.post.exists, "the composer stayed open")
        screen.expectFieldText("Moving day")
        XCTAssertEqual(screen.app.buttons["story-composer-font"].value as? String, "Body")
        XCTAssertEqual(screen.canvas.value as? String, "Ocean")
        XCTAssertTrue(screen.background("ocean").isSelected)
    }

    @MainActor
    func testASuccessfulPostDismissesToTheStoriesTab() {
        let screen = StoryComposerScreen.openComposer()
        screen.background("ocean").tap()
        screen.type(Self.body)

        screen.post.tap()

        screen.expectClosed()
        screen.expectLabel(screen.element("stories-probe-posted"), "\(Self.body)|#1F5F8B|display|none|my-story")
    }

    // MARK: - MSGR-23.15-IOS AC2

    /// The Stories fixture's Tenants Union (5 members on its seeded roster) is a Send to row that can be selected, and
    /// Post then names that group.
    @MainActor
    func testTenantsUnionIsAGroupStoryRowThatCanBeSelected() {
        let screen = StoryComposerScreen.openComposer()
        let group = screen.app.buttons["story-composer-audience-group-\(StoryComposerScreen.tenantsUnion)"]
        let myStory = screen.app.buttons["story-composer-audience-my-story"]

        XCTAssertTrue(group.waitForExistence(timeout: UIWait.standard))
        XCTAssertEqual(group.label, "Tenants Union, Group story · 5 members")
        XCTAssertFalse(group.isSelected)
        XCTAssertTrue(myStory.isSelected)

        group.tap()
        screen.expect("Tenants Union is selected") { group.isSelected && !myStory.isSelected }

        screen.type("Moving day")
        screen.post.tap()
        screen.expectClosed()
        screen.expectLabel(
            screen.element("stories-probe-posted"),
            "Moving day|#3E6B14|display|none|group:\(StoryComposerScreen.tenantsUnion)"
        )
    }

    // MARK: - AC4

    @MainActor
    func testBlankTextDisablesPost() {
        let screen = StoryComposerScreen.openComposer()
        XCTAssertFalse(screen.post.isEnabled)
        screen.type("Hi")
        screen.expectEnabled(screen.post)
    }

    @MainActor
    func testCancelWithTextAsksKeepEditingKeepsItAndDiscardCloses() {
        let screen = StoryComposerScreen.openComposer()
        screen.type("Moving day")

        screen.cancel.tap()
        let dialog = screen.app.alerts["Discard this story?"]
        XCTAssertTrue(dialog.waitForExistence(timeout: UIWait.standard))
        XCTAssertTrue(dialog.staticTexts["Discard this story?"].exists)
        XCTAssertTrue(dialog.buttons["Discard"].firstMatch.exists)
        XCTAssertTrue(dialog.buttons["Keep editing"].firstMatch.exists)

        dialog.buttons["Keep editing"].firstMatch.tap()
        XCTAssertTrue(dialog.waitForNonExistence(timeout: UIWait.standard))
        XCTAssertTrue(screen.post.exists, "back in the composer")
        screen.expectFieldText("Moving day")

        screen.cancel.tap()
        XCTAssertTrue(dialog.waitForExistence(timeout: UIWait.standard))
        dialog.buttons["Discard"].firstMatch.tap()
        screen.expectClosed()
        screen.expectLabel(screen.element("stories-probe-posted"), "none")
    }
}

/// Drives the composer (`story-composer-*` identifiers) over the Stories fixture.
@MainActor
struct StoryComposerScreen {
    /// The Stories fixture's Tenants Union group id (`StoriesFixture.group`).
    static let tenantsUnion = "5e1b8a3c-0d2f-4b6a-9c7e-1f2a3b4c5d6e"

    let app: XCUIApplication

    /// Launches registered with the Stories fixture on the Stories tab; `postOutcome` scripts the recorder and
    /// `media` (MSGR-23.9-IOS) the fixture the pick button picks instead of the system picker. The scripted camera
    /// (`-msgr-ui-test-camera fixture`) is on, since New photo story opens the camera (MSGR-31.10-IOS).
    static func openStoriesTab(
        postOutcome: String? = nil, media: String? = nil, arguments: [String] = []
    ) -> XCUIApplication {
        var arguments = [
            "-msgr-ui-test-keychain", "registered", "-msgr-ui-test-stories", "-msgr-ui-test-camera", "fixture",
        ] + arguments
        if let postOutcome {
            arguments += ["-msgr-ui-test-story-post", postOutcome]
        }
        if let media {
            arguments += ["-msgr-ui-test-story-media", media]
        }
        let app = MsgrLaunch.app(arguments: arguments)
        XCTAssertTrue(app.staticTexts["title-chats"].waitForExistence(timeout: UIWait.standard))
        app.tabBars.buttons["tab-stories"].tap()
        XCTAssertTrue(app.staticTexts["title-stories"].waitForExistence(timeout: UIWait.standard))
        return app
    }

    /// The Stories tab, then New text story.
    static func openComposer(postOutcome: String? = nil) -> StoryComposerScreen {
        let app = openStoriesTab(postOutcome: postOutcome)
        let button = app.buttons["New text story"]
        XCTAssertTrue(button.waitForExistence(timeout: UIWait.standard))
        button.tap()
        let screen = StoryComposerScreen(app: app)
        XCTAssertTrue(screen.post.waitForExistence(timeout: UIWait.standard))
        return screen
    }

    /// MSGR-31.10-IOS: New photo story opens the camera; its photo picker button closes it and opens the composer on
    /// Photo (the composer's own picker stays reachable that way).
    static func openPhotoComposer(in app: XCUIApplication) -> StoryComposerScreen {
        let button = app.buttons["New photo story"]
        XCTAssertTrue(button.waitForExistence(timeout: UIWait.standard))
        XCTAssertTrue(button.isEnabled, "New photo story is disabled")
        button.tap()
        let picker = app.buttons["camera-picker"]
        XCTAssertTrue(picker.waitForExistence(timeout: UIWait.standard), "New photo story did not open the camera")
        picker.tap()
        let screen = StoryComposerScreen(app: app)
        XCTAssertTrue(
            screen.post.waitForExistence(timeout: UIWait.standard),
            "the camera's photo picker did not open the story composer"
        )
        return screen
    }

    var post: XCUIElement {
        app.buttons["story-composer-post"]
    }

    var cancel: XCUIElement {
        app.buttons["story-composer-cancel"]
    }

    var field: XCUIElement {
        element("story-composer-text")
    }

    var canvas: XCUIElement {
        element("story-composer-canvas")
    }

    func background(_ name: String) -> XCUIElement {
        app.buttons["story-composer-background-\(name)"]
    }

    func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    func type(_ text: String) {
        XCTAssertTrue(field.waitForExistence(timeout: UIWait.standard))
        field.tap()
        field.typeText(text)
    }

    /// Add link › types `url` › Add.
    func addLink(_ url: String) {
        app.buttons["story-composer-add-link"].tap()
        let alert = app.alerts["Add link"]
        XCTAssertTrue(alert.waitForExistence(timeout: UIWait.standard))
        let entry = alert.textFields.firstMatch
        entry.tap()
        entry.typeText(url)
        alert.buttons["Add"].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: UIWait.standard))
    }

    /// AC5's inventory, each read off the live screen; Post's height is MEASURED, not just present.
    func expectInventory() {
        XCTAssertTrue(post.waitForExistence(timeout: UIWait.standard))
        let tab = app.buttons["story-composer-tab-text"]
        XCTAssertTrue(tab.exists)
        XCTAssertEqual(tab.label, "Text")
        XCTAssertTrue(tab.isSelected, "the Text tab is selected")
        // MSGR-23.9-IOS: Photo and Video sit beside Text, unselected.
        for (id, label) in [("photo", "Photo"), ("video", "Video")] {
            let segment = app.buttons["story-composer-tab-\(id)"]
            XCTAssertTrue(segment.exists, label)
            XCTAssertEqual(segment.label, label)
            XCTAssertFalse(segment.isSelected, "\(label) is not selected")
        }
        XCTAssertTrue(field.exists, "the Text canvas")
        XCTAssertEqual(app.buttons["story-composer-font"].label, "Font style")
        XCTAssertEqual(app.buttons["story-composer-add-link"].label, "Add link")
        let swatches = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'story-composer-background-'"))
        XCTAssertEqual(swatches.count, 6, "six Background colour options")
        XCTAssertEqual(
            swatches.allElementsBoundByIndex.map(\.label), ["Moss", "Ocean", "Plum", "Clay", "Ink", "Rose"]
        )
        XCTAssertTrue(background("moss").isSelected, "Moss is the default")
        XCTAssertEqual(swatches.allElementsBoundByIndex.filter(\.isSelected).count, 1)
        let audience = app.buttons["story-composer-audience-my-story"]
        XCTAssertTrue(audience.exists)
        XCTAssertEqual(audience.label, "My story, Everyone you have a chat with")
        XCTAssertTrue(audience.isSelected, "My story is selected by default")
        XCTAssertEqual(
            app.staticTexts["story-composer-footer"].label, "Visible for 24 hours. Viewers can reply privately."
        )
        let laidOut = NSPredicate { _, _ in post.frame.height >= 44 }
        let waiter = XCTWaiter().wait(
            for: [XCTNSPredicateExpectation(predicate: laidOut, object: nil)], timeout: UIWait.standard
        )
        XCTAssertEqual(waiter, .completed, "Post is \(post.frame.height) pt tall")
        XCTAssertFalse(post.isEnabled, "Post is disabled while the text is blank")
    }

    /// The composer is gone and the Stories tab shows again.
    func expectClosed() {
        XCTAssertTrue(post.waitForNonExistence(timeout: UIWait.standard))
        XCTAssertTrue(app.staticTexts["title-stories"].waitForExistence(timeout: UIWait.standard))
    }

    func expectFieldText(_ text: String) {
        let field = field
        expect("the field reads \(text)") { field.value as? String == text }
    }

    func expectFieldLength(_ count: Int) {
        let field = field
        expect("the field holds \(count) characters") { (field.value as? String)?.count == count }
        XCTAssertEqual((field.value as? String)?.count, count)
    }

    func expectValue(_ element: XCUIElement, _ value: String) {
        expect("\(element) reads \(value)") { element.value as? String == value }
    }

    func expectEnabled(_ element: XCUIElement) {
        expect("\(element) is enabled") { element.isEnabled }
    }

    func expectLabel(_ element: XCUIElement, _ label: String) {
        expect("never read \(label) (read \(element.exists ? element.label : "no element"))") {
            element.exists && element.label == label
        }
    }

    func expect(_ name: String, _ condition: @escaping () -> Bool) {
        let waiter = XCTWaiter().wait(
            for: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in condition() }, object: nil)],
            timeout: UIWait.standard
        )
        XCTAssertEqual(waiter, .completed, name)
    }
}
