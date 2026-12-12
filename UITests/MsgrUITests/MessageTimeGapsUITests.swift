import XCTest

/// MSGR-34.2-IOS: the measured time gaps and day-and-time label of the seeded `-msgr-ui-test-chats
/// conversation-time-gaps` conversation (`ConversationFixture.seedTimeGaps`, on the artboard day, now 14:07):
/// Mara 10:00, you 10:01, Mara 10:26, you 13:26. So the gaps are 1 min (the MSGR-4.14-IOS default, 3 pt, the same
/// literal `ConversationSpacingUITests` asserts), 25 min (12 pt) and 3 h (20 pt above a centred "Today · 13:26"
/// label, then the default 3 pt below it). The first message has its own label ("Today · 10:00").
///
/// Every gap is read from ONE accessibility snapshot of the message list, taken once three consecutive snapshots
/// agree (the list has settled), so a scroll between two separate frame queries can never skew a difference.
final class MessageTimeGapsUITests: XCTestCase {
    /// The MSGR-4.14-IOS default (`MsgrMetric.bubbleGap`).
    private static let bubbleGap: CGFloat = 3
    private static let timeGap: CGFloat = 12
    private static let labelGap: CGFloat = 20
    /// Frames can land on pixel, not point, boundaries.
    private static let accuracy: CGFloat = 0.75

    private static let first = "message-bubble-mara-okafor-gap-1000"
    private static let second = "message-bubble-mara-okafor-gap-1001"
    private static let third = "message-bubble-mara-okafor-gap-1026"
    private static let fourth = "message-bubble-mara-okafor-gap-1326"
    private static let firstLabel = "message-time-label-mara-okafor-gap-1000"
    private static let fourthLabel = "message-time-label-mara-okafor-gap-1326"

    private struct Node: Equatable {
        let frame: CGRect
        let label: String
        let type: XCUIElement.ElementType
    }

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testGapsGrowWithTheTimeBetweenMessagesAndALongPauseGetsALabel() throws {
        let app = Self.openConversation()
        let snapshot = try Self.settled(
            in: app,
            requiring: [Self.first, Self.second, Self.third, Self.fourth, Self.firstLabel, Self.fourthLabel]
        )
        let nodes = snapshot.nodes

        // 1 minute apart: the default gap, and no label between them.
        XCTAssertEqual(Self.gap(nodes, Self.first, Self.second), Self.bubbleGap, accuracy: Self.accuracy, "1 min")
        // 25 minutes apart: 12 pt, still no label.
        XCTAssertEqual(Self.gap(nodes, Self.second, Self.third), Self.timeGap, accuracy: Self.accuracy, "25 min")
        // 3 hours apart: 20 pt above the label, then the default gap between the label and the message.
        XCTAssertEqual(Self.gap(nodes, Self.third, Self.fourthLabel), Self.labelGap, accuracy: Self.accuracy, "3 h")
        XCTAssertEqual(
            Self.gap(nodes, Self.fourthLabel, Self.fourth), Self.bubbleGap, accuracy: Self.accuracy,
            "label -> message"
        )
        // Only the first message and the one after the long pause carry a label.
        let labels = nodes.keys.filter { $0.hasPrefix("message-time-label-") }
        XCTAssertEqual(Set(labels), [Self.firstLabel, Self.fourthLabel], "a label between close messages")
    }

    @MainActor
    func testTheLabelIsCentredStaticTextWithTheFormattedDayAndTime() throws {
        let app = Self.openConversation()
        let snapshot = try Self.settled(in: app, requiring: [Self.firstLabel, Self.fourthLabel])
        let label = try XCTUnwrap(snapshot.nodes[Self.fourthLabel])

        XCTAssertEqual(label.label, "Today \u{00B7} 13:26")
        XCTAssertEqual(try XCTUnwrap(snapshot.nodes[Self.firstLabel]).label, "Today \u{00B7} 10:00")
        XCTAssertEqual(label.type, .staticText, "plain static text, not a button or a heading element")
        XCTAssertEqual(label.frame.midX, snapshot.listFrame.midX, accuracy: 1, "centred in the message list")
    }

    // MARK: - Helpers

    @MainActor
    private static func openConversation() -> XCUIApplication {
        let app = MsgrLaunch.app(arguments: [
            "-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "conversation-time-gaps",
        ])
        let row = app.buttons["chat-row-mara-okafor"]
        XCTAssertTrue(row.waitForExistence(timeout: 10), "Mara's chat row never appeared")
        row.tap()
        let title = app.descendants(matching: .any).matching(identifier: "conversation-title").firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 10), "the conversation never opened")
        return app
    }

    /// `lower`'s top minus `upper`'s bottom; NaN (an assertion failure) when either is missing.
    private static func gap(_ nodes: [String: Node], _ upper: String, _ lower: String) -> CGFloat {
        guard let top = nodes[upper], let bottom = nodes[lower] else { return .nan }
        return bottom.frame.minY - top.frame.maxY
    }

    private struct Snapshot: Equatable {
        let nodes: [String: Node]
        let listFrame: CGRect
    }

    /// The bubbles and time labels from one snapshot, once three consecutive snapshots hold every `required` element
    /// with identical frames. Bounded: 15 s.
    @MainActor
    private static func settled(in app: XCUIApplication, requiring required: [String]) throws -> Snapshot {
        let deadline = ProcessInfo.processInfo.systemUptime + 15
        var previous: Snapshot?
        var agreeing = 0
        var last: Snapshot?
        while ProcessInfo.processInfo.systemUptime < deadline {
            guard let current = snapshot(in: app), required.allSatisfy({ current.nodes[$0] != nil }) else {
                previous = nil
                agreeing = 0
                continue
            }
            last = current
            agreeing = current == previous ? agreeing + 1 : 1
            previous = current
            if agreeing >= 3 {
                return current
            }
        }
        let unsettled: Snapshot? = nil
        return try XCTUnwrap(
            unsettled,
            "the message list never settled with \(required); last snapshot: \(String(describing: last))"
        )
    }

    /// From the message list's own subtree, never a whole-tree snapshot (MSGR-24.2-IOS, `ConversationTree`).
    @MainActor
    private static func snapshot(in app: XCUIApplication) -> Snapshot? {
        guard let root = ConversationTree.messageList(in: app) else { return nil }
        var nodes: [String: Node] = [:]
        for node in ConversationTree.nodes(root) {
            let identifier = node.identifier
            let tracked = identifier.hasPrefix("message-bubble-") || identifier.hasPrefix("message-time-label-")
            if tracked, nodes[identifier] == nil {
                nodes[identifier] = Node(frame: node.frame, label: node.label, type: node.elementType)
            }
        }
        return Snapshot(nodes: nodes, listFrame: root.frame)
    }
}
