import XCTest

/// MSGR-4.14-IOS: the measured vertical gaps of the seeded Conversation artboard (`-msgr-ui-test-chats conversation`,
/// `ConversationFixture`): two adjacent bubbles sit about 3 pt apart, while the deliberate structure around them —
/// the typing line under the last bubble — keeps the pre-change 10 pt (the system row above the first bubble now has
/// the first message's time label under it, MSGR-34.2-IOS). The seeded
/// rows carry no reactions and draw their time / status inside the bubble, so a bubble's frame is its whole row and
/// the frame gap is exactly the list's gap. The ticket's "date headers or unread markers" do not exist on this
/// screen; the system row and the typing line are the deliberate structure it has.
///
/// Every gap is read from ONE accessibility snapshot, taken once three consecutive snapshots agree (the list has
/// settled), so a scroll between two separate frame queries can never skew a difference.
final class ConversationSpacingUITests: XCTestCase {
    /// About 3 pt (the ticket's "like 3px"); far from the old 10 pt either way.
    private static let bubbleGap: CGFloat = 3
    /// The unchanged structural gap (`MsgrMetric.messageSpacing`).
    private static let structuralGap: CGFloat = 10
    /// Frames can land on pixel, not point, boundaries.
    private static let accuracy: CGFloat = 0.75

    /// The gap above a day-and-time label (`MsgrMetric.timeGapLabelSpacing`, MSGR-34.2-IOS).
    private static let labelGap: CGFloat = 20

    private static let system = "message-system-mara-okafor-system"
    private static let questionLabel = "message-time-label-mara-okafor-1358"
    private static let question = "message-bubble-mara-okafor-1358"
    private static let reply = "message-bubble-mara-okafor-1402"
    private static let callMe = "message-bubble-mara-okafor-1406"
    private static let typing = "conversation-typing"

    override func setUp() {
        continueAfterFailure = false
    }

    /// AC1: incoming -> outgoing (13:58 -> the quoted 14:02 reply) and outgoing -> incoming (14:02 -> 14:06).
    @MainActor
    func testAdjacentBubblesSitThreePointsApart() throws {
        let app = Self.openConversation(fixture: "conversation")
        let frames = try Self.settledFrames(in: app, requiring: [Self.question, Self.reply, Self.callMe])

        XCTAssertEqual(
            Self.gap(frames, from: Self.question, to: Self.reply), Self.bubbleGap, accuracy: Self.accuracy,
            "incoming -> outgoing"
        )
        XCTAssertEqual(
            Self.gap(frames, from: Self.reply, to: Self.callMe), Self.bubbleGap, accuracy: Self.accuracy,
            "outgoing -> incoming"
        )
    }

    /// AC1 across content kinds: the incoming voice message (MSGR-5.5-IOS, `conversation-attachments`, 14:04) sits the
    /// same 3 pt above the 14:06 text bubble.
    @MainActor
    func testAVoiceBubbleSitsThreePointsAboveTheNextBubble() throws {
        let app = Self.openConversation(fixture: "conversation-attachments")
        let frames = try Self.settledFrames(in: app, requiring: [Self.callMe])
        let callMe = try XCTUnwrap(frames[Self.callMe])
        // The bubble immediately above 14:06: the voice message, the newest row before it.
        let voice = try XCTUnwrap(
            frames.filter { $0.key.hasPrefix("message-bubble-") && $0.value.maxY <= callMe.minY + Self.accuracy }
                .values.max { $0.maxY < $1.maxY },
            "no bubble above \(Self.callMe)"
        )

        XCTAssertEqual(callMe.minY - voice.maxY, Self.bubbleGap, accuracy: Self.accuracy, "voice -> text")
    }

    /// AC2: last bubble -> typing line keeps the pre-change 10 pt. Changing the list's one spacing to 3 pt would fail
    /// this. MSGR-34.2-IOS: the first message now has its day-and-time label between the system row and the 13:58
    /// bubble: system row -> label is the artboard's 20 pt (10 pt column gap + 10 pt margin), label -> bubble the
    /// default 3 pt.
    @MainActor
    func testStructuralSeparationsKeepTheirGap() throws {
        let app = Self.openConversation(fixture: "conversation")
        let frames = try Self.settledFrames(
            in: app,
            requiring: [Self.system, Self.questionLabel, Self.question, Self.callMe, Self.typing]
        )

        XCTAssertEqual(
            Self.gap(frames, from: Self.system, to: Self.questionLabel), Self.labelGap, accuracy: Self.accuracy,
            "system -> time label"
        )
        XCTAssertEqual(
            Self.gap(frames, from: Self.questionLabel, to: Self.question), Self.bubbleGap, accuracy: Self.accuracy,
            "time label -> bubble"
        )
        XCTAssertEqual(
            Self.gap(frames, from: Self.callMe, to: Self.typing), Self.structuralGap, accuracy: Self.accuracy,
            "bubble -> typing"
        )
    }

    // MARK: - Helpers

    @MainActor
    private static func openConversation(fixture: String) -> XCUIApplication {
        let app = MsgrLaunch.app(arguments: ["-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", fixture])
        let row = app.buttons["chat-row-mara-okafor"]
        XCTAssertTrue(row.waitForExistence(timeout: 10), "Mara's chat row never appeared")
        row.tap()
        let title = app.descendants(matching: .any).matching(identifier: "conversation-title").firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 10), "the conversation never opened")
        return app
    }

    /// `lower`'s top minus `upper`'s bottom; NaN (an assertion failure) when either is missing.
    private static func gap(_ frames: [String: CGRect], from upper: String, to lower: String) -> CGFloat {
        guard let top = frames[upper], let bottom = frames[lower] else { return .nan }
        return bottom.minY - top.maxY
    }

    /// The frames of every bubble, system row and the typing line from one snapshot, once three consecutive snapshots
    /// (each a full accessibility round trip) hold every `required` element with identical frames. Bounded: 15 s.
    @MainActor
    private static func settledFrames(
        in app: XCUIApplication,
        requiring required: [String]
    ) throws -> [String: CGRect] {
        let deadline = ProcessInfo.processInfo.systemUptime + 15
        var previous: [String: CGRect]?
        var agreeing = 0
        var last: [String: CGRect]?
        while ProcessInfo.processInfo.systemUptime < deadline {
            guard let current = frames(in: app), required.allSatisfy({ current[$0] != nil }) else {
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
        let unsettled: [String: CGRect]? = nil
        return try XCTUnwrap(
            unsettled,
            "the message list never settled with \(required); last snapshot: \(String(describing: last))"
        )
    }

    /// From the message list's own subtree (bubbles, system rows and the typing line all live in it), never a
    /// whole-tree snapshot (MSGR-24.2-IOS, `ConversationTree`).
    @MainActor
    private static func frames(in app: XCUIApplication) -> [String: CGRect]? {
        guard let root = ConversationTree.messageList(in: app) else { return nil }
        var frames: [String: CGRect] = [:]
        for node in ConversationTree.nodes(root) {
            let identifier = node.identifier
            let tracked = identifier.hasPrefix("message-bubble-") || identifier.hasPrefix("message-system-")
                || identifier.hasPrefix("message-time-label-") || identifier == typing
            if tracked, frames[identifier] == nil {
                frames[identifier] = node.frame
            }
        }
        return frames
    }
}
