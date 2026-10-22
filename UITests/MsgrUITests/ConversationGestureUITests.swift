import XCTest

/// Real bubble gestures exercise the recognition path as well as the quote geometry's unit tests.
final class ConversationGestureUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testVerticalDragStartingOnAQuotableBubbleScrollsWithoutQuoting() {
        let screen = ConversationRelayoutScreen.open()
        let before = screen.settled("before vertical bubble drag")
        guard let (point, distance) = Self.verticalDragTarget(in: screen.app, layout: before) else {
            XCTFail("no hittable quotable body with room for a vertical drag: \(before.summary)")
            return
        }
        let window = screen.app.windows.firstMatch
        let origin = window.frame.origin
        let start = window.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: point.x - origin.x, dy: point.y - origin.y))
        start.press(
            forDuration: 0.05,
            thenDragTo: start.withOffset(CGVector(dx: 0, dy: distance)),
            withVelocity: .slow,
            thenHoldForDuration: 0.3
        )
        let after = screen.settled("after vertical bubble drag")
        screen.assertDrawn(after, "after vertical bubble drag")
        XCTAssertNotEqual(after.visibleMixed, before.visibleMixed, "the vertical bubble drag did not scroll history")
        XCTAssertFalse(
            Self.element("conversation-quote-draft", in: screen.app).exists,
            "vertical scrolling quoted a row"
        )
    }

    @MainActor
    func testCaptionlessVoiceMessageDoesNotQuoteOnARightwardSwipe() {
        let app = XCUIApplication()
        app.launchArguments += [
            "-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "conversation-attachments",
        ]
        app.launch()
        let row = app.buttons["chat-row-mara-okafor"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        // seedAttachments writes this voice message without a text caption, so ConversationRow.isQuotable is false.
        let waveform = Self.element("voice-waveform", in: app)
        XCTAssertTrue(waveform.waitForExistence(timeout: 10))
        XCTAssertTrue(waveform.isHittable, "the swipe must touch the captionless voice bubble")
        let start = waveform.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.5))
        start.press(
            forDuration: 0.05,
            thenDragTo: start.withOffset(CGVector(dx: 140, dy: 0)),
            withVelocity: .slow,
            thenHoldForDuration: 0.1
        )
        let screen = ConversationRelayoutScreen(app: app, scrolling: ConversationScrollingScreen(app: app))
        screen.assertDrawn(screen.settled("after nonquotable swipe"), "after nonquotable swipe")
        XCTAssertFalse(Self.element("conversation-quote-draft", in: app).exists, "a captionless attachment was quoted")
    }

    /// MixedShape's text/reply/paragraph cases are quotable; system and attachment cases are excluded.
    /// Pick from the actual settled viewport, not a fixed row that a smaller phone might clip.
    @MainActor
    private static func verticalDragTarget(in app: XCUIApplication, layout: RelayoutLayout) -> (CGPoint, CGFloat)? {
        for index in layout.visibleMixed.sorted() where [0, 1, 2, 4, 6].contains(index % 7) {
            let body = app.staticTexts["message-body-mixed-history-\(index)"]
            guard body.isHittable else { continue }
            let visible = body.frame.intersection(layout.list)
            guard !visible.isNull, visible.width > 0, visible.height > 0 else { continue }
            let point = CGPoint(x: visible.midX, y: visible.midY)
            let distance = min(220, layout.list.maxY - point.y - 12)
            if distance >= 120 {
                return (point, distance)
            }
        }
        return nil
    }

    @MainActor
    private static func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }
}
