import UIKit
import XCTest

@MainActor
final class NativeMenuPressUITests: XCTestCase, PressTraceReading {
    override func setUp() {
        continueAfterFailure = false
    }

    func testCountryMenuTriggerUsesItsOriginalTargetAtAccessibilitySize() throws {
        let app = MsgrLaunch.app(arguments: [
            "-msgr-ui-test-keychain", "empty", "-msgr-ui-test-press-probe",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
        ])
        let picker = app.buttons["registration-country"]
        XCTAssertTrue(picker.waitForExistence(timeout: UIWait.standard))
        let size = picker.frame.size
        picker.press(forDuration: 0.35)
        let country = app.descendants(matching: .any)["msgr-menu-country-GB"].firstMatch
        XCTAssertTrue(country.waitForExistence(timeout: UIWait.standard))
        XCTAssertEqual(country.label, "United Kingdom +44")
        XCTAssertTrue(country.isHittable)
        XCTAssertTrue(app.frame.contains(country.frame))
        country.tap()
        let field = app.textFields["registration-number-field"]
        let selected = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value BEGINSWITH '+44'"),
            object: field
        )
        XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: UIWait.standard), .completed)
        let trace = try waitForRelease("registration-country", in: app)
        let held = trace.map(\.paint).filter(\.pressed)
        // The native menu can take the touch before the spring settles. Every painted frame while the
        // trigger owns the touch must still belong to the original label, including at large text sizes.
        XCTAssertTrue(held.contains { $0.painted.minX < $0.nominal.minX && $0.opacity > 0 })
        for paint in held {
            XCTAssertEqual(paint.nominal.width, size.width, accuracy: 1)
            XCTAssertEqual(paint.nominal.height, size.height, accuracy: 1)
        }
        let restored = try XCTUnwrap(trace.last?.paint)
        XCTAssertEqual(restored.opacity, 0)
        XCTAssertEqual(restored.painted, restored.nominal)
        XCTAssertEqual(
            restored.nominal.width,
            picker.frame.width,
            accuracy: 1,
            "the selected prefix sets the new width"
        )
    }

    func testSlidingFromMessageToReplyPaintsAndSelectsTheAction() throws {
        try verifySlidingToReply(in: PressFeedbackUITests.conversationApp())
    }

    func testSlidingToReplyWaitsForPresentationBeyondOneSecond() throws {
        let app = PressFeedbackUITests.conversationApp(extra: ["-msgr-ui-test-delay-menu-presentation"])
        try verifySlidingToReply(in: app)
        let json = try XCTUnwrap(app.staticTexts["press-trace-message-menu-reply"].value as? String)
        let trace = try JSONDecoder().decode(PressFeedbackUITests.Trace.self, from: Data(json.utf8))
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(trace.menuPresentationDelay), 1.5)
    }

    private func verifySlidingToReply(in app: XCUIApplication) throws {
        let trigger = app.descendants(matching: .any)["message-body-mara-okafor-1402"].firstMatch
        XCTAssertTrue(trigger.waitForExistence(timeout: UIWait.standard))
        trigger.press(forDuration: 1)
        let id = "message-menu-reply"
        let reply = app.buttons[id]
        XCTAssertTrue(reply.waitForExistence(timeout: UIWait.standard))
        let frame = reply.frame
        // Measure UIKit's menu placement, then start the selection gesture with the menu closed.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.1)).tap()
        let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: reply)
        XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: UIWait.standard), .completed)
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let target = origin.withOffset(CGVector(dx: frame.midX - app.frame.minX, dy: frame.midY - app.frame.minY))
        // Keep the finger stationary past the native menu handoff before starting the slide.
        trigger.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 3.5, thenDragTo: target, withVelocity: .slow, thenHoldForDuration: 0.6)
        XCTAssertTrue(app.buttons["conversation-quote-clear"].waitForExistence(timeout: UIWait.standard))
        _ = try waitForTrace(id, in: app, signal: "Reply painted during continuous selection", gesture: 1) { samples in
            samples.contains {
                $0.paint.pressed && $0.paint.isExpanded
                    && abs($0.paint.nominal.width - frame.width) <= 1
                    && abs($0.paint.nominal.height - frame.height) <= 1
            }
        }
    }

    func testHoldingCountryRowPaddingPaintsAndSelectsTheWholeAction() throws {
        let app = MsgrLaunch.app(arguments: ["-msgr-ui-test-keychain", "empty", "-msgr-ui-test-press-probe"])
        let picker = app.buttons["registration-country"]
        XCTAssertTrue(picker.waitForExistence(timeout: UIWait.standard))
        picker.tap()
        let id = "msgr-menu-country-GB"
        let country = app.descendants(matching: .any)[id].firstMatch
        XCTAssertTrue(country.waitForExistence(timeout: UIWait.standard))
        let size = country.frame.size
        // Hold the empty padding beyond the country name, clear of the scroll indicator at the right edge.
        country.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).press(forDuration: 0.8)
        let selected = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value BEGINSWITH '+44'"),
            object: app.textFields["registration-number-field"]
        )
        XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: UIWait.standard), .completed)
        try assertActionPaint(id, size: size, in: app)
    }

    func testDiscardAlertPaintsItsNativeActionTargets() throws {
        let app = StoryComposerScreen.openStoriesTab(media: "photo", arguments: ["-msgr-ui-test-press-probe"])
        app.buttons["New photo story"].tap()
        let screen = StoryComposerScreen(app: app)
        let pick = screen.element("story-composer-pick")
        XCTAssertTrue(pick.waitForExistence(timeout: UIWait.standard))
        pick.tap()
        screen.expectEnabled(screen.post)
        screen.cancel.tap()
        let alert = app.alerts["Discard this story?"]
        XCTAssertTrue(alert.waitForExistence(timeout: UIWait.standard))
        let keep = alert.buttons["Keep editing"].firstMatch
        let discard = alert.buttons["Discard"].firstMatch
        let keepFrame = keep.frame
        let discardFrame = discard.frame
        XCTAssertEqual(keepFrame.midY, discardFrame.midY, accuracy: 1)
        XCTAssertFalse(keepFrame.intersects(discardFrame.insetBy(dx: 1, dy: 1)))
        keep.press(forDuration: 0.8)
        XCTAssertTrue(alert.waitForNonExistence(timeout: UIWait.standard))
        screen.expectEnabled(screen.post)
        screen.cancel.tap()
        XCTAssertTrue(alert.waitForExistence(timeout: UIWait.standard))
        discard.press(forDuration: 0.8)
        screen.expectClosed()
        try assertActionPaint("msgr-alert-story-keep", size: keepFrame.size, in: app)
        try assertActionPaint("msgr-alert-story-discard", size: discardFrame.size, in: app)
    }

    func testAddLinkAlertPaintsItsNativeActionTargets() throws {
        let app = StoryComposerScreen.openStoriesTab(arguments: ["-msgr-ui-test-press-probe"])
        app.buttons["New text story"].tap()
        let screen = StoryComposerScreen(app: app)
        XCTAssertTrue(screen.post.waitForExistence(timeout: UIWait.standard))
        let addLink = app.buttons["story-composer-add-link"]
        addLink.tap()
        let alert = app.alerts["Add link"]
        XCTAssertTrue(alert.waitForExistence(timeout: UIWait.standard))
        let cancel = alert.buttons["Cancel"].firstMatch
        let cancelFrame = cancel.frame
        cancel.press(forDuration: 0.8)
        XCTAssertTrue(alert.waitForNonExistence(timeout: UIWait.standard))
        addLink.tap()
        XCTAssertTrue(alert.waitForExistence(timeout: UIWait.standard))
        let add = alert.buttons["Add"].firstMatch
        let addFrame = add.frame
        add.press(forDuration: 0.8)
        XCTAssertTrue(alert.waitForNonExistence(timeout: UIWait.standard))
        try assertActionPaint("msgr-alert-story-link-cancel", size: cancelFrame.size, in: app)
        try assertActionPaint("msgr-alert-story-link-add", size: addFrame.size, in: app)
    }

    private func assertActionPaint(_ id: String, size: CGSize, in app: XCUIApplication) throws {
        let trace = try waitForRelease(id, in: app)
        let held = try XCTUnwrap(trace.last { $0.paint.pressed && $0.paint.isExpanded && $0.paint.opacity == 1 })
        XCTAssertEqual(held.paint.nominal.width, size.width, accuracy: 1)
        XCTAssertEqual(held.paint.nominal.height, size.height, accuracy: 1)
    }

    func testNativeMenuPaintUsesTheReactionPaletteCell() throws {
        let app = PressFeedbackUITests.conversationApp()
        let body = app.descendants(matching: .any)["message-body-mara-okafor-1402"].firstMatch
        XCTAssertTrue(body.waitForExistence(timeout: UIWait.standard))
        body.press(forDuration: 1)
        let more = app.buttons["message-menu-more"]
        XCTAssertTrue(more.waitForExistence(timeout: UIWait.standard))
        let identified = app.descendants(matching: .any)["message-react-❤️"].firstMatch
        let palette = app.collectionViews.containing(.button, identifier: "message-menu-more").scrollViews.firstMatch
        let heart = identified.exists ? identified : palette.cells.firstMatch
        XCTAssertTrue(heart.waitForExistence(timeout: UIWait.standard))
        let size = heart.frame.size
        let center = heart.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        holdAndDragOff(from: center, offset: CGVector(dx: 0, dy: -180))
        let trace = try waitForRelease("message-reaction-palette", in: app)
        let held = try XCTUnwrap(trace.last { $0.paint.pressed && $0.paint.isExpanded })
        XCTAssertEqual(held.paint.nominal.width, size.width, accuracy: 1)
        XCTAssertEqual(held.paint.nominal.height, size.height, accuracy: 1)
    }
}
