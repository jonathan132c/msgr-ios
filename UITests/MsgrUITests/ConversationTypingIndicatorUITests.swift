import UIKit
import XCTest

/// MSGR-4.17-IOS: the animated typing row (design/msgr/Conversation.dc.html's `role="status"` line) on the real
/// conversation screen. One accessibility element labelled exactly "Mara is typing" with no dot elements; its pixels
/// MOVE in an ordinary launch and stay still under the DEBUG `-msgr-ui-test-reduce-motion` override (XCUITest cannot
/// turn the system's Reduce Motion on); and a peer's explicit stop removes it before the 15 s timer could.
///
/// The pixel tests read screenshots cropped to the row's own frame, so they first turn Block screenshots off in Privacy
/// (the conversation is a sensitive screen, black in a screenshot while it is on), then raise the row on demand with
/// the mixed-history launch's `ui-test-event typing`. Every wait is on the row's own signal (existence, a changed
/// screenshot), bounded; the reduced test's only interval is the measurement window itself.
final class ConversationTypingIndicatorUITests: XCTestCase {
    static let typingID = "conversation-typing"
    static let label = "Mara is typing"
    /// The production typing expiry (`TypingThrottle.incomingDisplay`): a row gone sooner was removed by the stop.
    static let expiry: TimeInterval = 15
    /// How long the reduced row is watched: more than one dot period (1.2 s) and over half a shimmer sweep (1.8 s).
    static let stillWindow: TimeInterval = 1.5

    override func setUp() {
        continueAfterFailure = false
    }

    // MARK: AC1 — one element, exact label, the dots not separate elements

    @MainActor
    func testTheTypingRowIsOneElementLabelledExactlyWithNoDotElements() throws {
        let app = MsgrLaunch.app(arguments: [
            "-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "conversation",
        ])
        let row = app.buttons["chat-row-mara-okafor"]
        XCTAssertTrue(row.waitForExistence(timeout: 10), "Mara's chat row never appeared")
        row.tap()

        // The artboard's typing row is visible for about 15 s after launch: every assertion runs inside that window.
        let typing = app.descendants(matching: .any).matching(identifier: Self.typingID).firstMatch
        XCTAssertTrue(typing.waitForExistence(timeout: UIWait.standard), "no typing row")
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: Self.typingID).count, 1)
        XCTAssertEqual(typing.label, Self.label, "the row's label is not exactly the copy")
        let snapshot = try app.snapshot()
        let labelled = Self.paths(in: snapshot).filter { $0.last?.label == Self.label }
        XCTAssertEqual(
            labelled.count,
            1,
            "the copy is exposed by more than the one row element: "
                + labelled.map { $0.suffix(2).map(Self.describe).joined(separator: " > ") }.joined(separator: " | ")
        )
        XCTAssertEqual(typing.descendants(matching: .any).count, 0, "the row exposes child elements (the dots?)")

        // Nothing else may sit inside the row's frame as its own element: the text and the dots are hidden in it.
        let frame = typing.frame
        let inside = Self.elements(in: snapshot).filter { element in
            element.identifier != Self.typingID && !element.frame.isEmpty && frame.contains(element.frame)
        }
        XCTAssertEqual(inside.map { "\($0.elementType.rawValue) '\($0.label)'" }, [], "separate elements in the row")
    }

    // MARK: AC4 — Reduce Motion: text and dots static (with the animated companion that proves the measurement)

    @MainActor
    func testUnderReduceMotionTheTypingRowsPixelsStayStill() {
        let (_, typing) = Self.raiseTypingRow(extraArguments: ["-msgr-ui-test-reduce-motion"])
        let first = typing.screenshot()
        XCTAssertTrue(Self.hasVisibleContent(first.image), "the row screenshot is blank: still blocked?")
        let reference = first.pngRepresentation
        let watchStart = Date()
        var samples = 1
        // At least three screenshots AND the whole window: one screenshot can take over 0.75 s on a hosted simulator.
        while Date().timeIntervalSince(watchStart) < Self.stillWindow || samples < 3 {
            XCTAssertTrue(typing.exists, "the typing row went away while it was being watched")
            XCTAssertEqual(
                typing.screenshot().pngRepresentation,
                reference,
                "the reduced typing row changed after \(Date().timeIntervalSince(watchStart)) s"
            )
            samples += 1
        }
    }

    @MainActor
    func testWithoutReduceMotionTheTypingRowsPixelsMove() {
        let (_, typing) = Self.raiseTypingRow(extraArguments: [])
        let first = typing.screenshot()
        XCTAssertTrue(Self.hasVisibleContent(first.image), "the row screenshot is blank: still blocked?")
        let reference = first.pngRepresentation
        let moved = NSPredicate { _, _ in
            typing.exists && typing.screenshot().pngRepresentation != reference
        }
        XCTAssertEqual(
            XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: moved, object: nil)], timeout: UIWait.probe),
            .completed,
            "the typing row's shimmer and dots never changed a pixel"
        )
    }

    // MARK: MSGR-4.30-IOS — the row appears whole, never cut at the list's bottom edge

    /// The bug: a row appearing under the newest message grew the list's content without moving it, so the typing
    /// row's bottom (its descenders and dots) sat below the list's visible bottom edge, cut off above the composer.
    @MainActor
    func testATypingRowAppearingAtTheNewestMessageIsWhollyInsideTheList() {
        Self.assertTypingRowAppearsInsideTheList(extraArguments: [])
    }

    /// The same at an accessibility text size, where the row is taller and the cut deeper.
    @MainActor
    func testAtAnAccessibilityTextSizeTheTypingRowIsWhollyInsideTheList() {
        Self.assertTypingRowAppearsInsideTheList(extraArguments: [
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL",
        ])
    }

    // MARK: AC5 — the stop event removes the row (not the timer)

    @MainActor
    func testATypingStopEventRemovesTheRowBeforeTheTimerCould() {
        let screen = ConversationRelayoutScreen.open()
        // The clock runs from the typing event's Send tap to the row's absence, seen before the keyboard is dismissed:
        // on a slow hosted simulator the keyboard round trips alone took ~9 s of a 15 s budget.
        let sent = screen.perform(event: "ui-test-event typing")
        let typing = screen.app.descendants(matching: .any).matching(identifier: Self.typingID).firstMatch
        if !typing.waitForExistence(timeout: UIWait.probe) {
            var seen = Set<Int>()
            screen.reach(ConversationRelayoutScreen.newest, seen: &seen)
        }
        XCTAssertTrue(typing.waitForExistence(timeout: UIWait.probe), "the typing row never appeared")

        screen.send(event: "ui-test-event typing-stop")
        XCTAssertTrue(
            screen.app.staticTexts["message-body-mixed-history-\(ConversationRelayoutScreen.newest)"].exists,
            "the newest message is not built, so the typing row's absence would prove nothing"
        )
        let gone = NSPredicate(format: "exists == false")
        XCTAssertEqual(
            XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: gone, object: typing)], timeout: UIWait.probe),
            .completed,
            "the typing row stayed after the stop event"
        )
        XCTAssertLessThan(
            Date().timeIntervalSince(sent),
            Self.expiry,
            "the row may have gone through the 15 s timer, not the stop event"
        )
    }
}

// MARK: - Helpers

@MainActor
private extension ConversationTypingIndicatorUITests {
    /// Launches the mixed history (plus `extraArguments`), turns Block screenshots off, opens Mara's chat, brings the
    /// newest message on screen, and only THEN raises the typing row with `ui-test-event typing`.
    ///
    /// The row lives for the production 15 s expiry from the event. Reaching and settling the list are polling reads
    /// (several scoped reads each since MSGR-24.2-IOS, `ConversationTree`), so they run before the clock starts; after
    /// the event only the row's own signals are awaited (existence, then hittable), each bounded.
    static func raiseTypingRow(extraArguments: [String]) -> (ConversationRelayoutScreen, XCUIElement) {
        let app = MsgrLaunch.app(arguments: [
            "-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "conversation",
            "-msgr-ui-test-scroll", "mixed",
        ] + extraArguments)
        turnOffBlockScreenshots(in: app)
        let screen = ConversationRelayoutScreen(app: app, scrolling: ConversationScrollingScreen(app: app))
        screen.enterConversation()
        var seen = Set<Int>()
        screen.reach(ConversationRelayoutScreen.newest, seen: &seen)
        screen.bounce(atTop: false)
        _ = screen.settled("the newest message on screen")
        screen.perform(event: "ui-test-event typing")
        let typing = app.descendants(matching: .any).matching(identifier: typingID).firstMatch
        XCTAssertTrue(typing.waitForExistence(timeout: UIWait.probe), "the typing row never appeared")
        if !waitUntilHittable(typing) {
            screen.bounce(atTop: false)
        }
        XCTAssertTrue(waitUntilHittable(typing), "the typing row is not on screen")
        return (screen, typing)
    }

    /// MSGR-4.30-IOS: settles the mixed history at its newest message, raises the typing row with the keyboard LEFT
    /// UP (so no later viewport resize can re-pin the list and hide the bug), then waits — bounded, on the layout's
    /// own reads — for the row's frame to lie wholly inside the message list's visible frame. A measured layout
    /// proof: the row merely existing (or being hittable, which a partly visible row already is) proves nothing.
    static func assertTypingRowAppearsInsideTheList(
        extraArguments: [String],
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let app = MsgrLaunch.app(arguments: [
            "-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "conversation",
            "-msgr-ui-test-scroll", "mixed",
        ] + extraArguments)
        let screen = ConversationRelayoutScreen(app: app, scrolling: ConversationScrollingScreen(app: app))
        screen.enterConversation(file: file, line: line)
        var seen = Set<Int>()
        screen.reach(ConversationRelayoutScreen.newest, seen: &seen, file: file, line: line)
        screen.bounce(atTop: false)
        _ = screen.settled("the newest message on screen", file: file, line: line)
        // The keyboard comes up first and the list re-pins to it; only the event itself grows the content.
        screen.send(event: "ui-test-event typing", file: file, line: line)
        let typing = app.descendants(matching: .any).matching(identifier: typingID).firstMatch
        XCTAssertTrue(
            typing.waitForExistence(timeout: UIWait.probe),
            "the typing row never appeared",
            file: file,
            line: line
        )
        var last = "no layout read"
        let inside = NSPredicate { _, _ in
            guard let list = ConversationTree.messageList(in: app),
                  let row = ConversationTree.nodes(list).first(where: { $0.identifier == typingID })
            else { return false }
            last = "row \(row.frame) list \(list.frame)"
            return row.frame.height > 0
                && row.frame.minY >= list.frame.minY - frameSlack
                && row.frame.maxY <= list.frame.maxY + frameSlack
        }
        XCTAssertEqual(
            XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: inside, object: nil)], timeout: UIWait.probe),
            .completed,
            "the typing row is cut off at the list's bottom edge: \(last)",
            file: file,
            line: line
        )
    }

    /// Layout rounding between two frames read from the accessibility tree, not a clip.
    static let frameSlack: CGFloat = 0.5

    /// Waits (bounded by `UIWait.probe`) for `element` to be on screen; whether it is.
    static func waitUntilHittable(_ element: XCUIElement) -> Bool {
        let hittable = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isHittable == true"), object: element)
        return XCTWaiter.wait(for: [hittable], timeout: UIWait.probe) == .completed
    }

    /// Settings > Privacy > Block screenshots off, then back to the Chats tab (each step waits on its own element).
    static func turnOffBlockScreenshots(in app: XCUIApplication) {
        let settings = app.tabBars.buttons["tab-settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: UIWait.standard), "no Settings tab")
        settings.tap()
        let privacy = app.buttons["settings-row-privacy"]
        XCTAssertTrue(privacy.waitForExistence(timeout: UIWait.standard), "Privacy row never appeared")
        privacy.tap()
        let toggle = app.descendants(matching: .any).matching(identifier: "privacy-row-block-screenshots").firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: UIWait.standard), "Block screenshots row never appeared")
        // Clear of the home-indicator strip too: on a 6.1" phone (iPhone 15) the row sits at the bottom edge once the
        // Stories and In-app sounds rows are above it, where it is "hittable" but a tap never reaches the switch.
        let bottom = app.windows.firstMatch.frame.maxY - 80
        for _ in 0 ..< 3 where !toggle.isHittable || toggle.frame.maxY > bottom {
            app.swipeUp()
        }
        if toggle.value as? String == "1" {
            toggle.tap()
        }
        let off = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '0'"), object: toggle)
        XCTAssertEqual(XCTWaiter.wait(for: [off], timeout: UIWait.standard), .completed, "Block screenshots stayed on")
        app.buttons["privacy-back"].tap()
        let chats = app.tabBars.buttons["tab-chats"]
        XCTAssertTrue(chats.waitForExistence(timeout: UIWait.standard), "Back did not pop Privacy")
        chats.tap()
    }

    /// Every element of an accessibility snapshot, depth first.
    static func elements(in snapshot: any XCUIElementSnapshot) -> [any XCUIElementSnapshot] {
        var all: [any XCUIElementSnapshot] = []
        var stack: [any XCUIElementSnapshot] = [snapshot]
        while let node = stack.popLast() {
            all.append(node)
            stack.append(contentsOf: node.children)
        }
        return all
    }

    /// Every element of an accessibility snapshot with its ancestors (root first), depth first.
    static func paths(in snapshot: any XCUIElementSnapshot) -> [[any XCUIElementSnapshot]] {
        var all: [[any XCUIElementSnapshot]] = []
        var stack: [[any XCUIElementSnapshot]] = [[snapshot]]
        while let path = stack.popLast(), let node = path.last {
            all.append(path)
            stack.append(contentsOf: node.children.map { path + [$0] })
        }
        return all
    }

    /// One element for a failure message: type, identifier and frame.
    static func describe(_ element: any XCUIElementSnapshot) -> String {
        "\(element.elementType.rawValue)#\(element.identifier)@\(element.frame.integral)"
    }

    /// Whether `image` has any pixel brighter than near-black: a secured (blocked) capture is uniformly black.
    static func hasVisibleContent(_ image: UIImage) -> Bool {
        guard let cgImage = image.cgImage else { return false }
        let width = cgImage.width
        let height = cgImage.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return false }
        return stride(from: 0, to: pixels.count, by: 4).contains { index in
            pixels[index] > 0x30 || pixels[index + 1] > 0x30 || pixels[index + 2] > 0x30
        }
    }
}
