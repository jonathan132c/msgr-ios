import UIKit
import XCTest

/// MSGR-5.11-IOS, on the DEBUG-only seeded launch `-msgr-ui-test-chats conversation-links`: Mara's conversation plus an
/// incoming and an outgoing message with two web links each and an incoming decoy whose text only looks like links
/// (`ConversationFixture.seedLinks`). The links are tapped as rendered, so each tap runs the production path —
/// SwiftUI's link tap, then the message list's open handler (`MessageLinkOpening`, which refuses anything but
/// http(s)) — and reaches the browser hand-off, which a UI-test launch records in the `ui-test-opened-url` probe
/// instead of opening Safari (`UITestOpenURLProbe`). Nothing here reaches a server.
final class ConversationLinkUITests: XCTestCase {
    private static let incomingID = "mara-okafor-1408"
    private static let outgoingID = "mara-okafor-1409"
    private static let decoyID = "mara-okafor-1410"
    /// The probe's label before anything was handed to the browser.
    private static let nothingOpened = "none"

    override func setUp() {
        continueAfterFailure = false
    }

    /// AC1 + AC3: rendering, scrolling and tapping text that only looks like a link open nothing; each of the two
    /// links in the received message and in the outgoing message hands exactly its own URL — query and fragment kept,
    /// the surrounding punctuation left out — to the browser.
    @MainActor
    func testEachTappedLinkHandsExactlyItsURLToTheBrowser() {
        let app = Self.openConversation()
        let probe = Self.element("ui-test-opened-url", in: app)
        XCTAssertTrue(probe.waitForExistence(timeout: 10), "no opened-URL probe")

        let incoming = Self.element("message-bubble-\(Self.incomingID)", in: app)
        let outgoing = Self.element("message-bubble-\(Self.outgoingID)", in: app)
        let decoy = Self.element("message-bubble-\(Self.decoyID)", in: app)
        XCTAssertTrue(decoy.waitForExistence(timeout: 10), "no decoy message")
        XCTAssertTrue(incoming.exists && outgoing.exists, "the linked messages are missing")

        // Receiving and rendering opened nothing; neither does scrolling the list.
        let messages = Self.element("conversation-messages", in: app)
        messages.swipeDown()
        messages.swipeUp()
        XCTAssertEqual(probe.label, Self.nothingOpened, "rendering or scrolling opened a URL")

        // The decoy's javascript: URL and bare host are plain text: tapping across them opens nothing.
        let decoyBody = Self.element("message-body-\(Self.decoyID)", in: app)
        for offset in [0.3, 0.5, 0.8] {
            decoyBody.coordinate(withNormalizedOffset: CGVector(dx: offset, dy: 0.5)).tap()
        }
        XCTAssertFalse(
            Self.wait(for: probe, notLabel: Self.nothingOpened, timeout: 2),
            "tapping a javascript: URL or a bare host opened \(probe.label)"
        )

        // The bodies read exactly as sent: links are attributes over the text, never a rewrite of it.
        XCTAssertEqual(
            Self.element("message-body-\(Self.incomingID)", in: app).label,
            "Agenda:\nhttps://a.example/p?q=1#top.\nMap\n(https://münchen.example/w#k)"
        )
        XCTAssertEqual(
            Self.element("message-body-\(Self.outgoingID)", in: app).label,
            "Tickets:\nhttps://t.example/o?id=7#s!\nAlso\nhttp://ex.net/a/b, thanks"
        )
        let taps = [
            LinkTap(messageID: Self.incomingID, line: 1, text: "https://a.example/p?q=1#top"),
            // The internationalized host is opened as Foundation parsed it: kept, percent-encoded or IDNA-encoded.
            LinkTap(messageID: Self.incomingID, line: 3, text: "https://münchen.example/w#k", opens: [
                "https://münchen.example/w#k",
                "https://m%C3%BCnchen.example/w#k",
                "https://xn--mnchen-3ya.example/w#k",
            ]),
            LinkTap(messageID: Self.outgoingID, line: 1, text: "https://t.example/o?id=7#s"),
            LinkTap(messageID: Self.outgoingID, line: 3, text: "http://ex.net/a/b"),
        ]
        var previous = Self.nothingOpened
        for tap in taps {
            Self.tapLink(tap, in: app)
            XCTAssertTrue(
                Self.wait(for: probe, notLabel: previous, timeout: UIWait.standard),
                "tapping \(tap.text) handed nothing to the browser"
            )
            XCTAssertTrue(tap.opens.contains(probe.label), "tapping \(tap.text) opened \(probe.label)")
            previous = probe.label
        }
    }

    /// AC2: a linked bubble keeps its long-press menu (Reply, Copy) and swipe-to-quote.
    @MainActor
    func testALinkedBubbleKeepsItsMenuAndSwipeToQuote() {
        let app = Self.openConversation()
        let outgoingBody = Self.element("message-body-\(Self.outgoingID)", in: app)
        XCTAssertTrue(outgoingBody.waitForExistence(timeout: 10), "no outgoing linked message")

        // Long press the first line ("Tickets:"), away from the links.
        let reply = app.buttons["message-menu-reply"]
        var attempt = 0
        while attempt < 3, !reply.exists {
            attempt += 1
            outgoingBody.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.08)).press(forDuration: 1.0)
            _ = reply.waitForExistence(timeout: UIWait.standard)
        }
        XCTAssertTrue(reply.exists, "no Reply in a linked message's menu after \(attempt) long press(es)")
        XCTAssertTrue(app.buttons["message-menu-copy"].exists, "no Copy in a linked message's menu")
        reply.tap()
        let draft = Self.element("conversation-quote-draft", in: app)
        XCTAssertTrue(draft.waitForExistence(timeout: UIWait.standard), "Reply on a linked message drew no reply bar")
        app.buttons["conversation-quote-clear"].tap()
        XCTAssertTrue(draft.waitForNonExistence(timeout: UIWait.standard), "the reply bar never cleared")

        // Swipe the received linked bubble right from its first line ("Agenda:").
        let incomingBody = Self.element("message-body-\(Self.incomingID)", in: app)
        let start = incomingBody.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.08))
        let end = start.withOffset(CGVector(dx: 140, dy: 0))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.1)
        XCTAssertTrue(draft.waitForExistence(timeout: UIWait.standard), "swiping a linked message did not quote it")
        XCTAssertEqual(
            Self.element("ui-test-opened-url", in: app).label,
            Self.nothingOpened,
            "the long press or the swipe opened a URL"
        )
    }

    // MARK: - Helpers

    /// One link to tap: the message it is in, the body line it sits on (each seeded body has four short lines, the
    /// links on the second and fourth), its visible text, and the URLs that may reach the browser (by default exactly
    /// its text).
    private struct LinkTap {
        static let bodyLines = 4

        let messageID: String
        let line: Int
        let text: String
        let opens: Set<String>

        init(messageID: String, line: Int, text: String, opens: Set<String>? = nil) {
            self.messageID = messageID
            self.line = line
            self.text = text
            self.opens = opens ?? [text]
        }
    }

    /// Taps `tap`'s link as a user would: its own accessibility link element when XCUITest exposes one, otherwise a
    /// point on its line inside the rendered body (just past the line's start, inside the link text). On iOS 17 a
    /// SwiftUI `Text` reaches XCUITest as one static text, its links not addressable on their own (VoiceOver reaches
    /// each through the body's "Open link …" actions, pinned by MessageLinksTests), so the point tap is the usual path
    /// — and still SwiftUI's own link hit-testing, the production handler.
    @MainActor
    private static func tapLink(_ tap: LinkTap, in app: XCUIApplication) {
        let bubble = element("message-bubble-\(tap.messageID)", in: app)
        let linkElement = link(tap.text, in: bubble)
        if linkElement.exists {
            XCTAssertFalse(linkElement.label.isEmpty, "the link \(tap.text) has no accessible label")
            linkElement.tap()
            return
        }
        let body = element("message-body-\(tap.messageID)", in: app)
        XCTAssertTrue(body.waitForExistence(timeout: UIWait.standard), "no body for \(tap.messageID)")
        let lineHeight = body.frame.height / CGFloat(LinkTap.bodyLines)
        let point = CGVector(dx: 24, dy: lineHeight * (CGFloat(tap.line) + 0.5))
        body.coordinate(withNormalizedOffset: .zero).withOffset(point).tap()
    }

    @MainActor
    private static func openConversation() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "conversation-links"]
        app.launch()
        let row = app.buttons["chat-row-mara-okafor"]
        XCTAssertTrue(row.waitForExistence(timeout: 10), "Mara's chat row never appeared")
        row.tap()
        return app
    }

    @MainActor
    private static func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    /// The link in `bubble` whose accessible label is its text `text` (or, failing an exact label, contains its host).
    @MainActor
    private static func link(_ text: String, in bubble: XCUIElement) -> XCUIElement {
        let links = bubble.descendants(matching: .link)
        let exact = links.matching(NSPredicate(format: "label == %@", text)).firstMatch
        if exact.exists {
            return exact
        }
        let host = URLComponents(string: text)?.host ?? text
        return links.matching(NSPredicate(format: "label CONTAINS %@", host)).firstMatch
    }

    /// Waits until `element`'s label is something other than `label`; false when it never changes within `timeout`.
    @MainActor
    private static func wait(for element: XCUIElement, notLabel label: String, timeout: TimeInterval) -> Bool {
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label != %@", label), object: element)
        return XCTWaiter.wait(for: [changed], timeout: timeout) == .completed
    }
}

@MainActor
extension ConversationLinkUITests {
    /// AC2: invoke the actual menu Copy and paste into the production composer.
    /// A unique prior pasteboard value prevents a missing Copy from reusing an earlier result.
    func testCopyKeepsTheCompleteLinkedMessageWhenPastedIntoTheComposer() {
        UIPasteboard.general.string = "MSGR Copy baseline \(UUID().uuidString)"
        let app = Self.openConversation()
        let body = Self.element("message-body-\(Self.outgoingID)", in: app)
        XCTAssertTrue(body.waitForExistence(timeout: 10))
        body.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.08)).press(forDuration: 1)
        let copy = app.buttons["message-menu-copy"]
        XCTAssertTrue(copy.waitForExistence(timeout: UIWait.standard))
        copy.tap()

        let composer = Self.element("conversation-composer", in: app)
        XCTAssertTrue(composer.waitForExistence(timeout: UIWait.standard))
        XCTAssertFalse(app.buttons["conversation-send"].exists)
        XCTAssertTrue(composer.value as? String == "" || composer.value as? String == "Message")
        composer.tap()
        composer.press(forDuration: 1)
        let pasteVisible = NSPredicate { _, _ in
            app.menuItems["Paste"].exists || app.buttons["Paste"].exists
        }
        XCTAssertEqual(
            XCTWaiter.wait(
                for: [XCTNSPredicateExpectation(predicate: pasteVisible, object: app)],
                timeout: UIWait.standard
            ),
            .completed
        )
        let paste = app.menuItems["Paste"].exists ? app.menuItems["Paste"] : app.buttons["Paste"]
        paste.tap()
        let expected = "Tickets:\nhttps://t.example/o?id=7#s!\nAlso\nhttp://ex.net/a/b, thanks"
        let pasted = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", expected), object: composer
        )
        XCTAssertEqual(XCTWaiter.wait(for: [pasted], timeout: UIWait.standard), .completed)
        XCTAssertEqual(composer.value as? String, expected)
        XCTAssertEqual(Self.element("ui-test-opened-url", in: app).label, Self.nothingOpened)
    }
}
