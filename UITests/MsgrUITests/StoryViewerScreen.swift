import XCTest

/// MSGR-23.12-IOS: drives the story viewer over the Stories fixture. Every wait returns as soon as its condition holds
/// (bounded by `UIWait.standard`); the story clock only moves through the probe's step buttons.
@MainActor
struct StoryViewerScreen {
    let app: XCUIApplication

    /// Launches registered with the Stories fixture (plus Sam Ito's media row, reduced motion, or Block screenshots
    /// off so a screenshot shows the viewer's own pixels) on the Stories tab.
    static func openStoriesTab(
        media: Bool = false, reduceMotion: Bool = false, screenshotsOff: Bool = false
    ) -> XCUIApplication {
        var arguments = ["-msgr-ui-test-keychain", "registered", "-msgr-ui-test-stories"]
        if media {
            arguments.append("-msgr-ui-test-stories-media")
        }
        if reduceMotion {
            arguments.append("-msgr-ui-test-reduce-motion")
        }
        if screenshotsOff {
            arguments.append("-msgr-ui-test-stories-screenshots-off")
        }
        let app = MsgrLaunch.app(arguments: arguments)
        XCTAssertTrue(app.staticTexts["title-chats"].waitForExistence(timeout: UIWait.standard))
        app.tabBars.buttons["tab-stories"].tap()
        XCTAssertTrue(app.staticTexts["title-stories"].waitForExistence(timeout: UIWait.standard))
        return app
    }

    var stage: XCUIElement {
        app.descendants(matching: .any).matching(identifier: "story-viewer-stage").firstMatch
    }

    /// Taps the production Stories row of `name` and waits for the viewer's header.
    func open(_ name: String) {
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "View \(name)’s story")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: UIWait.standard), name)
        row.tap()
        expectName(name)
    }

    /// A point on the stage below the header (`y` of the window), `x` across its width.
    func stageCoordinate(atX x: CGFloat, y: CGFloat = 0.5) -> XCUICoordinate {
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y))
    }

    func tapStage(atX x: CGFloat) {
        stageCoordinate(atX: x).tap()
    }

    /// MSGR-23.6-IOS: the reply bar's field and its React ❤️ / 😂 / 🔥 buttons (`heart`, `laugh`, `fire`).
    var replyField: XCUIElement {
        app.textFields["story-viewer-reply-field"]
    }

    func reactButton(_ name: String) -> XCUIElement {
        app.buttons["story-viewer-react-\(name)"]
    }

    /// The field reads empty: no typed text (an empty iOS text field reports its placeholder as its value).
    func expectReplyFieldEmpty() {
        let field = replyField
        let empty = NSPredicate { _, _ in
            let value = field.value as? String ?? ""
            return field.exists && (value.isEmpty || value == field.placeholderValue)
        }
        let waiter = XCTWaiter().wait(
            for: [XCTNSPredicateExpectation(predicate: empty, object: nil)], timeout: UIWait.standard
        )
        XCTAssertEqual(waiter, .completed, "the reply field still reads \(field.value ?? "nothing")")
    }

    func step(_ milliseconds: Int64) {
        let button = app.buttons["story-viewer-probe-step-\(milliseconds)"]
        XCTAssertTrue(button.waitForExistence(timeout: UIWait.standard))
        button.tap()
    }

    /// Performs the stage's VoiceOver custom action `name` ("Previous story" / "Next story") through the probe, which
    /// walks the app's UIKit accessibility tree (XCUITest cannot perform a custom action), and waits for its outcome.
    func performStageAction(_ name: String) {
        let id = name == "Previous story" ? "story-viewer-probe-action-previous" : "story-viewer-probe-action-next"
        let button = app.buttons[id]
        XCTAssertTrue(button.waitForExistence(timeout: UIWait.standard))
        button.tap()
        expectProbe("story-viewer-probe-action", "performed \(name)")
    }

    func expectName(_ name: String) {
        expectLabel(element("story-viewer-name"), name)
    }

    func expectSubtitle(_ subtitle: String) {
        expectLabel(element("story-viewer-subtitle"), subtitle)
    }

    func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    func expectStageLabel(_ label: String) {
        expectLabel(stage, label)
    }

    func expectProbe(_ identifier: String, _ value: String) {
        expectLabel(app.descendants(matching: .any).matching(identifier: identifier).firstMatch, value)
    }

    func expectLabel(_ element: XCUIElement, _ label: String) {
        let matches = NSPredicate { _, _ in element.exists && element.label == label }
        let waiter = XCTWaiter().wait(
            for: [XCTNSPredicateExpectation(predicate: matches, object: nil)], timeout: UIWait.standard
        )
        let read = element.exists ? element.label : "no element"
        XCTAssertEqual(waiter, .completed, "never read \(label) (read \(read))")
    }

    /// The viewer is gone and the Stories tab shows again.
    func expectDismissed() {
        XCTAssertTrue(element("story-viewer-name").waitForNonExistence(timeout: UIWait.standard))
        XCTAssertTrue(app.staticTexts["title-stories"].waitForExistence(timeout: UIWait.standard))
    }
}
