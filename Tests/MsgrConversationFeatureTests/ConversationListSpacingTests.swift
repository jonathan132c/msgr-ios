@testable import MsgrConversationFeature
import XCTest

/// MSGR-34.2-IOS: the time rule layered over the kind gaps (`ConversationStyle.messageListSpacing`), over real rows:
/// every message kind and direction alike, system rows left alone, the first message labelled, the label's own gaps.
final class ConversationListSpacingTests: XCTestCase {
    private let base: Int64 = 1_791_000_000_000
    private let minute: Int64 = 60000

    private func spacing(_ rows: [ConversationRow]) -> (
        topGaps: [ConversationRow.ID: CGFloat],
        labels: [ConversationRow.ID: ConversationTimeLabel]
    ) {
        ConversationStyle.messageListSpacing(rows: rows) { "label \($0)" }
    }

    /// The same five deltas through every kind and both directions give the same gap and label presence.
    func testTheRuleAppliesToEveryKindAndDirection() {
        let kinds: [Shape] = [
            Shape(id: "text-in", kind: .incoming, attachment: nil),
            Shape(id: "text-out", kind: .outgoing, attachment: nil),
            Shape(id: "photo", kind: .incoming, attachment: .photo),
            Shape(id: "voice", kind: .outgoing, attachment: .voice(durationMs: 42000, waveform: nil)),
            Shape(id: "file", kind: .outgoing, attachment: .file(name: "notes.pdf", size: "12 KB")),
            Shape(id: "view-once", kind: .incoming, attachment: .viewOnce(openable: true)),
        ]
        let expectations: [Expectation] = [
            Expectation(delta: 1_199_000, gap: 3, labelled: false),
            Expectation(delta: 1_200_000, gap: 12, labelled: false),
            Expectation(delta: 7_200_000, gap: 12, labelled: false),
            Expectation(delta: 7_201_000, gap: 3, labelled: true),
        ]
        for shape in kinds {
            for expected in expectations {
                let rows = [
                    row("first", .incoming, at: base),
                    row(shape.id, shape.kind, at: base + expected.delta, shape.attachment),
                ]

                let result = spacing(rows)

                let context = "\(shape.id) after \(expected.delta) ms"
                XCTAssertEqual(result.topGaps[shape.id], expected.gap, context)
                XCTAssertEqual(result.labels[shape.id] != nil, expected.labelled, context)
            }
        }
    }

    private struct Shape {
        let id: String
        let kind: ConversationRow.Kind
        let attachment: AttachmentRowContent.Kind?
    }

    private struct Expectation {
        let delta: Int64
        let gap: CGFloat
        let labelled: Bool
    }

    func testALabelledMessageSitsTwentyPointsBelowItsPredecessorAndThreeBelowItsLabel() throws {
        let rows = [row("a", .incoming, at: base), row("b", .outgoing, at: base + 3 * 3_600_000)]

        let result = spacing(rows)

        let label = try XCTUnwrap(result.labels["b"])
        XCTAssertEqual(label.gapAbove, 20)
        XCTAssertEqual(label.text, "label \(base + 3 * 3_600_000)")
        XCTAssertEqual(result.topGaps["b"], ConversationStyle.bubbleGap, "label -> message is the default gap")
    }

    func testTheFirstMessageHasALabelAndNoGapAbove() throws {
        let result = spacing([row("a", .incoming, at: base), row("b", .outgoing, at: base + minute)])

        XCTAssertEqual(try XCTUnwrap(result.labels["a"]).gapAbove, 0)
        XCTAssertEqual(result.topGaps["a"], ConversationStyle.bubbleGap)
        XCTAssertNil(result.labels["b"])
        XCTAssertEqual(result.topGaps["b"], 3)
    }

    /// A system row keeps its kind gap, never gets a label and is never "the previous message".
    func testSystemRowsAreLeftAloneAndSkipped() throws {
        let rows = [
            row("system", .system, at: 0),
            row("a", .incoming, at: base),
            row("system-2", .system, at: 0),
            row("b", .outgoing, at: base + minute),
        ]

        let result = spacing(rows)

        XCTAssertNil(result.labels["system"])
        XCTAssertNil(result.labels["system-2"])
        XCTAssertEqual(result.topGaps["system"], 0)
        XCTAssertEqual(result.topGaps["system-2"], 10)
        XCTAssertEqual(try XCTUnwrap(result.labels["a"]).gapAbove, 20, "a label under a system row")
        XCTAssertEqual(result.topGaps["a"], 3)
        XCTAssertNil(result.labels["b"], "1 min after a, whatever stands between")
        XCTAssertEqual(result.topGaps["b"], 10, "the system row's gap is kept, not lowered to 3")
    }

    func testAMessageAfterASystemRowTakesTheLargerOfTheTwoGaps() {
        let rows = [
            row("a", .incoming, at: base),
            row("system", .system, at: 0),
            row("b", .outgoing, at: base + 30 * minute),
        ]

        XCTAssertEqual(spacing(rows).topGaps["b"], 12)
    }

    /// A pending row stamped before a stored one is the default gap with no label.
    func testAPendingRowOutOfOrderGetsNoLabel() {
        let result = spacing([row("a", .incoming, at: base), row("pending", .outgoing, at: base - 5 * 3_600_000)])

        XCTAssertNil(result.labels["pending"])
        XCTAssertEqual(result.topGaps["pending"], 3)
    }

    func testTheKindGapsAreUnchangedWhenNoTimeRuleApplies() {
        let rows = [
            row("a", .incoming, at: base),
            row("b", .outgoing, at: base + minute),
            row("c", .incoming, at: base + 2 * minute),
        ]

        let result = spacing(rows)

        XCTAssertEqual(result.topGaps["b"], ConversationStyle.topGaps(rows: rows)["b"])
        XCTAssertEqual(result.topGaps["c"], ConversationStyle.topGaps(rows: rows)["c"])
    }

    func testAnEmptyListHasNothing() {
        let result = spacing([])

        XCTAssertTrue(result.topGaps.isEmpty)
        XCTAssertTrue(result.labels.isEmpty)
    }

    private func row(
        _ id: String,
        _ kind: ConversationRow.Kind,
        at timestamp: Int64,
        _ attachment: AttachmentRowContent.Kind? = nil
    ) -> ConversationRow {
        let attachments = attachment.map { [AttachmentRowContent(position: 0, kind: $0, label: "Attachment")] } ?? []
        var row = ConversationRow(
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
        row.timestamp = timestamp
        return row
    }
}
