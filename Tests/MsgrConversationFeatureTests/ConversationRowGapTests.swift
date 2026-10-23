@testable import MsgrConversationFeature
import XCTest

/// MSGR-4.14-IOS: the message list's vertical gaps. Two adjacent bubbles sit `bubbleGap` (3 pt) apart whatever they
/// hold; anything touching a system row, and the notices, typing line and sentinel under the rows, keep
/// `messageSpacing` (10 pt). Changing `messageSpacing` to 3 in place would fail every 10 pt assertion here.
final class ConversationRowGapTests: XCTestCase {
    func testAdjacentBubblesSitThreePointsApartAndSystemRowsKeepTenPoints() {
        let rows = [
            Self.row("system", .system),
            Self.row("question", .incoming),
            Self.row("reply", .outgoing),
            Self.row("call-me", .incoming),
            Self.row("notice", .system),
        ]

        let gaps = ConversationStyle.topGaps(rows: rows)

        XCTAssertEqual(gaps.count, rows.count)
        XCTAssertEqual(gaps["system"], 0, "the first row gains no gap above it")
        XCTAssertEqual(gaps["question"], 10, "system -> bubble keeps the structural gap")
        XCTAssertEqual(gaps["reply"], 3, "incoming -> outgoing is the bubble gap")
        XCTAssertEqual(gaps["call-me"], 3, "outgoing -> incoming is the bubble gap")
        XCTAssertEqual(gaps["notice"], 10, "bubble -> system keeps the structural gap")
    }

    func testEveryBubbleContentKindGetsTheSameGap() {
        let rows = [
            Self.row("text", .incoming),
            Self.row("photo", .incoming, attachment: .photo),
            Self.row("voice", .outgoing, attachment: .voice(durationMs: 42000, waveform: nil)),
            Self.row("file", .outgoing, attachment: .file(name: "notes.pdf", size: "12 KB")),
            Self.row("view-once", .incoming, attachment: .viewOnce(openable: true)),
            Self.row("downloading", .incoming, attachment: .downloading),
            Self.row("text-2", .outgoing),
        ]

        let gaps = ConversationStyle.topGaps(rows: rows)

        for id in ["photo", "voice", "file", "view-once", "downloading", "text-2"] {
            XCTAssertEqual(gaps[id], ConversationStyle.bubbleGap, id)
        }
    }

    func testTheGapDependsOnlyOnTheNeighbouringKinds() {
        XCTAssertEqual(ConversationStyle.gap(between: .incoming, and: .incoming), 3)
        XCTAssertEqual(ConversationStyle.gap(between: .outgoing, and: .outgoing), 3)
        XCTAssertEqual(ConversationStyle.gap(between: .incoming, and: .outgoing), 3)
        XCTAssertEqual(ConversationStyle.gap(between: .outgoing, and: .incoming), 3)
        XCTAssertEqual(ConversationStyle.gap(between: .system, and: .incoming), 10)
        XCTAssertEqual(ConversationStyle.gap(between: .outgoing, and: .system), 10)
        XCTAssertEqual(ConversationStyle.gap(between: .system, and: .system), 10)
    }

    func testAnEmptyListHasNoGaps() {
        XCTAssertTrue(ConversationStyle.topGaps(rows: []).isEmpty)
    }

    func testTrailingElementsKeepTheStructuralGapAfterRows() {
        let gaps = ConversationStyle.trailingGaps(hasRows: true, present: [false, true, true, false, true])

        XCTAssertEqual(gaps, [10, 10, 10, 10, 10])
    }

    func testTheFirstTrailingElementOfAnEmptyListGainsNoGap() {
        // An empty conversation that failed to load: the load-failed line, then the sentinel. Before MSGR-4.14-IOS the
        // line opened the stack (no spacing above) and the sentinel sat one `messageSpacing` under it.
        let gaps = ConversationStyle.trailingGaps(hasRows: false, present: [false, false, true, true])

        XCTAssertEqual(gaps, [0, 0, 0, 10])
    }

    func testAnEmptyListWithNothingButTheSentinelGainsNoGap() {
        XCTAssertEqual(ConversationStyle.trailingGaps(hasRows: false, present: [false, true]), [0, 0])
    }

    private static func row(
        _ id: String,
        _ kind: ConversationRow.Kind,
        attachment: AttachmentRowContent.Kind? = nil
    ) -> ConversationRow {
        let attachments = attachment.map { [AttachmentRowContent(position: 0, kind: $0, label: "Attachment")] } ?? []
        return ConversationRow(
            id: id,
            kind: kind,
            text: kind == .system ? "System line" : (attachments.isEmpty ? "Body" : ""),
            caption: kind == .system ? "" : "14:02",
            quoteAuthor: nil,
            quoteText: nil,
            action: nil,
            isSafetyNumberChange: false,
            attachments: attachments
        )
    }
}
