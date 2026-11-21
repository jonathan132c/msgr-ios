import XCTest

/// MSGR-23.12-IOS: the story viewer opened from the production Stories tab over a real encrypted store
/// (`-msgr-ui-test-stories`), its ONE clock stepped through the DEBUG probe (never by sleeping) and its hidden progress
/// read as measured values from the probe (`story-viewer-probe-bars` / `-fill`).
final class StoryViewerUITests: XCTestCase {
    static let tomatoes = "First tomatoes of the year. Bring a bag Saturday."

    override func setUp() {
        continueAfterFailure = false
    }

    // MARK: AC1, AC8

    @MainActor
    func testMaraOpensAtHerSecondStoryAndFiveSecondsLaterShowsTheThird() {
        let app = StoryViewerScreen.openStoriesTab()
        let viewer = StoryViewerScreen(app: app)
        viewer.open("Mara Okafor")
        viewer.expectSubtitle("2 h ago · 2 of 3")
        XCTAssertEqual(viewer.stage.label, Self.tomatoes)
        viewer.expectProbe("story-viewer-probe-bars", "3")
        viewer.step(5000)
        viewer.expectSubtitle("2 h ago · 3 of 3")
    }

    @MainActor
    func testATapOnTheLeftThirdShowsTheFirstStory() {
        let app = StoryViewerScreen.openStoriesTab()
        let viewer = StoryViewerScreen(app: app)
        viewer.open("Mara Okafor")
        viewer.expectSubtitle("2 h ago · 2 of 3")
        viewer.tapStage(atX: 0.15)
        viewer.expectSubtitle("23 h ago · 1 of 3")
        viewer.tapStage(atX: 0.8)
        viewer.expectSubtitle("2 h ago · 2 of 3")
    }

    @MainActor
    func testAFullyViewedRowOpensAtItsFirstStory() {
        let app = StoryViewerScreen.openStoriesTab()
        let viewer = StoryViewerScreen(app: app)
        viewer.open("Priya Lal")
        viewer.expectSubtitle("21 h ago · 1 of 2")
    }

    /// AC8, always dark: with the SYSTEM appearance set to light and then dark, the viewer opened from the Stories tab
    /// is a black stage with white chrome. Block screenshots is off in this store, so the screenshot shows the
    /// viewer's own pixels: below the story (the reply bar's place) is black, and the brightest pixel of the author's
    /// name and of Close is white — over the story's green, so dark chrome could not pass.
    @MainActor
    func testTheViewerIsABlackStageWithWhiteChromeInLightAndDarkAppearance() throws {
        let device = XCUIDevice.shared
        let original = device.appearance
        defer { device.appearance = original }
        for appearance in [XCUIDevice.Appearance.light, .dark] {
            device.appearance = appearance
            let app = StoryViewerScreen.openStoriesTab(screenshotsOff: true)
            let viewer = StoryViewerScreen(app: app)
            viewer.open("Mara Okafor")
            viewer.expectSubtitle("2 h ago · 2 of 3")
            let screenshot = try XCTUnwrap(CallScreenshot(XCUIScreen.main.screenshot().image), "no screenshot")
            let window = app.windows.firstMatch.frame
            let below = CGPoint(x: window.maxX - 12, y: window.maxY - 60)
            let stage = try XCTUnwrap(screenshot.pixel(at: below), "no pixel at \(below)")
            XCTAssertTrue(stage.allSatisfy { $0 <= 4 }, "\(appearance): the stage is \(stage), not black")
            for identifier in ["story-viewer-name", "story-viewer-close"] {
                let frame = viewer.element(identifier).frame
                let brightest = try XCTUnwrap(Self.brightest(in: frame, of: screenshot), "\(identifier): no pixels")
                XCTAssertTrue(
                    brightest.allSatisfy { $0 >= 240 }, "\(appearance): \(identifier) is \(brightest), not white"
                )
            }
            app.terminate()
        }
    }

    /// AC8, registered sensitive: Block screenshots defaults on (MSGR-4.8-IOS), and while the viewer is presented a
    /// screenshot is black over the author's name, Close and the story's own white text — the pixels the test above
    /// proves are white when the protection is off.
    @MainActor
    func testTheOpenViewerIsBlackInAScreenshotWhileBlockScreenshotsIsOn() throws {
        let app = StoryViewerScreen.openStoriesTab()
        let viewer = StoryViewerScreen(app: app)
        viewer.open("Mara Okafor")
        viewer.expectSubtitle("2 h ago · 2 of 3")
        let screenshot = try XCTUnwrap(CallScreenshot(XCUIScreen.main.screenshot().image), "no screenshot")
        for identifier in ["story-viewer-name", "story-viewer-close", "story-viewer-stage"] {
            let frame = viewer.element(identifier).frame
            let brightest = try XCTUnwrap(Self.brightest(in: frame, of: screenshot), "\(identifier): no pixels")
            XCTAssertTrue(
                brightest.allSatisfy { $0 <= 4 },
                "\(identifier) is visible in a screenshot (\(brightest)): the viewer is not protected"
            )
        }
    }

    /// The brightest pixel (highest channel sum) inside `rect`, in points.
    private static func brightest(in rect: CGRect, of screenshot: CallScreenshot) -> [Int]? {
        var brightest: [Int]?
        let step = 1 / screenshot.scale
        for y in stride(from: rect.minY, to: rect.maxY, by: step) {
            for x in stride(from: rect.minX, to: rect.maxX, by: step) {
                guard let rgb = screenshot.pixel(at: CGPoint(x: x, y: y)) else { continue }
                if brightest.map({ rgb.reduce(0, +) > $0.reduce(0, +) }) ?? true {
                    brightest = rgb
                }
            }
        }
        return brightest
    }

    // MARK: AC2

    @MainActor
    func testRowsFollowTheTabOrderAndTheLastRowDismissesToTheStoriesTab() {
        let app = StoryViewerScreen.openStoriesTab()
        let viewer = StoryViewerScreen(app: app)
        viewer.open("Mara Okafor")
        viewer.expectSubtitle("2 h ago · 2 of 3")
        viewer.step(5000)
        viewer.expectSubtitle("2 h ago · 3 of 3")
        for name in ["Tenants Union", "Jonas Reyes", "Dad", "Priya Lal"] {
            viewer.step(5000)
            viewer.expectName(name)
        }
        viewer.expectSubtitle("21 h ago · 1 of 2")
        viewer.step(5000)
        viewer.expectSubtitle("20 h ago · 2 of 2")
        viewer.step(5000)
        viewer.expectDismissed()
        XCTAssertTrue(app.staticTexts["stories-section-viewed"].waitForExistence(timeout: UIWait.standard))
    }

    // MARK: AC4

    @MainActor
    func testALongPressHoldsTheBarWhileTimePassesAndReleaseResumesIt() {
        let app = StoryViewerScreen.openStoriesTab()
        let viewer = StoryViewerScreen(app: app)
        viewer.open("Mara Okafor")
        viewer.step(2000)
        viewer.expectProbe("story-viewer-probe-fill", "0.40")
        app.buttons["story-viewer-probe-step-on-hold"].tap()
        viewer.stageCoordinate(atX: 0.6).press(forDuration: 3)
        viewer.expectProbe("story-viewer-probe-fill", "0.40")
        viewer.expectSubtitle("2 h ago · 2 of 3")
        viewer.step(2000)
        viewer.expectProbe("story-viewer-probe-fill", "0.80")
    }

    @MainActor
    func testReducedMotionShowsAStaticHalfBarAndNothingAdvancesOverTenSeconds() {
        let app = StoryViewerScreen.openStoriesTab(reduceMotion: true)
        let viewer = StoryViewerScreen(app: app)
        viewer.open("Mara Okafor")
        viewer.step(5000)
        viewer.step(5000)
        viewer.expectProbe("story-viewer-probe-fill", "0.50")
        viewer.expectSubtitle("2 h ago · 2 of 3")
    }

    // MARK: AC6

    @MainActor
    func testAnExpiredStoryIsSkippedWithItsBarAndNoneLeftDismisses() {
        let app = StoryViewerScreen.openStoriesTab()
        let viewer = StoryViewerScreen(app: app)
        viewer.open("Mara Okafor")
        viewer.tapStage(atX: 0.15)
        viewer.expectSubtitle("23 h ago · 1 of 3")
        app.buttons["story-viewer-pause"].tap()
        viewer.expectProbe("story-viewer-probe-bars", "3")
        viewer.step(60001)
        viewer.expectProbe("story-viewer-probe-bars", "2")
        viewer.expectSubtitle("2 h ago · 1 of 2")
        XCTAssertEqual(viewer.stage.label, Self.tomatoes)
        viewer.step(86_400_000)
        viewer.expectDismissed()
    }

    // MARK: AC7

    @MainActor
    func testTheStageIsOneLabelledElementAndNoBarIsExposed() throws {
        let app = StoryViewerScreen.openStoriesTab(media: true)
        let viewer = StoryViewerScreen(app: app)
        viewer.open("Sam Ito")
        XCTAssertEqual(viewer.stage.label, "Garden map")
        viewer.tapStage(atX: 0.8)
        viewer.expectStageLabel("Photo, Plot 14 at dawn")
        viewer.expectProbe("story-viewer-probe-bars", "3")
        // Three bars are drawn (the probe), yet nothing in the 3 pt bar row is an element VoiceOver could announce: the
        // only node there is the drawing's own unlabelled container (type other, no label or identifier).
        let exposed = try Self.nodes(in: app.snapshot()).filter { node in
            node.frame.height <= 4 && node.frame.width > 20 && (50 ... 60).contains(node.frame.minY)
                && (node.elementType != .other || !node.label.isEmpty || !node.identifier.isEmpty)
        }
        XCTAssertEqual(exposed.map(\.frame), [], "a progress bar is exposed to accessibility")
    }

    /// Every node of one snapshot of the tree.
    private static func nodes(in snapshot: any XCUIElementSnapshot) -> [any XCUIElementSnapshot] {
        [snapshot] + snapshot.children.flatMap { nodes(in: $0) }
    }

    // MARK: AC9

    @MainActor
    func testPauseStopsProgressAndPlayResumesIt() {
        let app = StoryViewerScreen.openStoriesTab()
        let viewer = StoryViewerScreen(app: app)
        viewer.open("Mara Okafor")
        viewer.step(2000)
        viewer.expectProbe("story-viewer-probe-fill", "0.40")
        let pause = app.buttons["story-viewer-pause"]
        XCTAssertEqual(pause.label, "Pause")
        pause.tap()
        viewer.expectLabel(pause, "Play")
        viewer.step(5000)
        viewer.expectProbe("story-viewer-probe-fill", "0.40")
        viewer.expectSubtitle("2 h ago · 2 of 3")
        pause.tap()
        viewer.expectLabel(pause, "Pause")
        viewer.step(2000)
        viewer.expectProbe("story-viewer-probe-fill", "0.80")
    }

    @MainActor
    func testGoToChatOpensTheOneToOneConversationWithTheAuthor() {
        let app = StoryViewerScreen.openStoriesTab()
        let viewer = StoryViewerScreen(app: app)
        viewer.open("Mara Okafor")
        app.buttons["story-viewer-more"].tap()
        let goToChat = app.buttons["Go to chat"]
        XCTAssertTrue(goToChat.waitForExistence(timeout: UIWait.standard))
        goToChat.tap()
        let title = app.descendants(matching: .any).matching(identifier: "conversation-title").firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: UIWait.standard))
        XCTAssertEqual(title.label, "Mara Okafor")
    }

    @MainActor
    func testCloseDismissesToTheStoriesTab() {
        let app = StoryViewerScreen.openStoriesTab()
        let viewer = StoryViewerScreen(app: app)
        viewer.open("Mara Okafor")
        app.buttons["story-viewer-close"].tap()
        viewer.expectDismissed()
    }

    @MainActor
    func testASwipeDownDismissesToTheStoriesTab() {
        let app = StoryViewerScreen.openStoriesTab()
        let viewer = StoryViewerScreen(app: app)
        viewer.open("Mara Okafor")
        viewer.stageCoordinate(atX: 0.5, y: 0.3).press(
            forDuration: 0.05, thenDragTo: viewer.stageCoordinate(atX: 0.5, y: 0.7)
        )
        viewer.expectDismissed()
    }

    // MARK: AC10

    @MainActor
    func testConfirmingTheLinkChipHandsTheURLToTheBrowser() {
        let app = StoryViewerScreen.openStoriesTab(media: true)
        let viewer = StoryViewerScreen(app: app)
        viewer.open("Sam Ito")
        app.buttons["story-viewer-link"].tap()
        XCTAssertTrue(app.staticTexts["Open garden.example?"].waitForExistence(timeout: UIWait.standard))
        app.buttons["Open"].tap()
        viewer.expectProbe("story-viewer-probe-opened-url", "https://garden.example/map")
    }

    @MainActor
    func testCancellingTheLinkChipHandsNothingOver() {
        let app = StoryViewerScreen.openStoriesTab(media: true)
        let viewer = StoryViewerScreen(app: app)
        viewer.open("Sam Ito")
        app.buttons["story-viewer-link"].tap()
        XCTAssertTrue(app.staticTexts["Open garden.example?"].waitForExistence(timeout: UIWait.standard))
        app.cancelDialog()
        XCTAssertTrue(app.staticTexts["Open garden.example?"].waitForNonExistence(timeout: UIWait.standard))
        viewer.expectProbe("story-viewer-probe-opened-url", "none")
        viewer.expectName("Sam Ito")
    }

    @MainActor
    func testAVideoPlaysWithSoundAndItsBarFillsOverItsDuration() {
        let app = StoryViewerScreen.openStoriesTab(media: true)
        let viewer = StoryViewerScreen(app: app)
        viewer.open("Sam Ito")
        viewer.tapStage(atX: 0.8)
        viewer.expectStageLabel("Photo, Plot 14 at dawn")
        viewer.tapStage(atX: 0.8)
        viewer.expectStageLabel("Video")
        viewer.expectProbe("story-viewer-probe-video", "rate=1.0 muted=false")
        viewer.step(21000)
        viewer.expectProbe("story-viewer-probe-fill", "0.50")
    }
}

// MARK: AC7 — the stage's VoiceOver actions

@MainActor
extension StoryViewerUITests {
    /// The stage element itself carries the Previous story / Next story VoiceOver actions, and performing them (as
    /// VoiceOver does, through the app's accessibility tree) moves the story like the taps.
    func testThePreviousAndNextStoryActionsAreExposedOnTheStageAndMoveTheStory() {
        let app = StoryViewerScreen.openStoriesTab(media: true)
        let viewer = StoryViewerScreen(app: app)
        viewer.open("Sam Ito")
        viewer.expectStageLabel("Garden map")
        viewer.performStageAction("Next story")
        viewer.expectProbe("story-viewer-probe-actions", "Next story,Previous story")
        viewer.expectStageLabel("Photo, Plot 14 at dawn")
        viewer.performStageAction("Next story")
        viewer.expectStageLabel("Video")
        viewer.performStageAction("Previous story")
        viewer.expectStageLabel("Photo, Plot 14 at dawn")
    }
}

// MARK: MSGR-23.6-IOS — the reply bar

@MainActor
extension StoryViewerUITests {
    /// The field names the author, focusing it stops the bar (measured: the probe's fill does not move and the 5 s
    /// advance does not fire while the clock steps), Send empties it and only then does time run again. A UI-test
    /// launch records the Send in the probe instead of reaching the network.
    func testTheReplyFieldNamesMaraHoldsTheStoryWhileFocusedAndSendEmptiesIt() {
        let app = StoryViewerScreen.openStoriesTab()
        let viewer = StoryViewerScreen(app: app)
        viewer.open("Mara Okafor")
        let field = viewer.replyField
        XCTAssertTrue(field.waitForExistence(timeout: UIWait.standard))
        XCTAssertEqual(field.placeholderValue, "Reply to Mara…")
        viewer.step(2000)
        viewer.expectProbe("story-viewer-probe-fill", "0.40")

        field.tap()
        viewer.step(5000)
        viewer.expectProbe("story-viewer-probe-fill", "0.40")
        viewer.expectSubtitle("2 h ago · 2 of 3")

        field.typeText("Count me in\n")
        viewer.expectProbe("story-viewer-probe-sent", "reply:Count me in")
        viewer.expectReplyFieldEmpty()
        viewer.step(2000)
        viewer.expectProbe("story-viewer-probe-fill", "0.80")
    }

    func testEachReactButtonSendsItsOwnReaction() {
        let app = StoryViewerScreen.openStoriesTab()
        let viewer = StoryViewerScreen(app: app)
        viewer.open("Mara Okafor")
        viewer.expectProbe("story-viewer-probe-sent", "none")
        for (name, emoji) in [("heart", "❤️"), ("laugh", "😂"), ("fire", "🔥")] {
            let button = viewer.reactButton(name)
            XCTAssertTrue(button.waitForExistence(timeout: UIWait.standard), name)
            XCTAssertEqual(button.label, "React \(emoji)")
            button.tap()
            viewer.expectProbe("story-viewer-probe-sent", "react:\(emoji)")
        }
    }
}
