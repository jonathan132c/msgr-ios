import MsgrDesign
import SwiftUI

/// The day-and-time label above a message that follows a long pause (MSGR-34.2-IOS).
public struct ConversationTimeLabel: Equatable, Sendable {
    /// "Today · 14:02", "Thursday, Dec 3 · 14:02", ...
    public let text: String
    /// The space above the label.
    public let gapAbove: CGFloat
}

// MARK: - Time gaps and labels (MSGR-34.2-IOS, design/msgr/TimeGapsConversation.dc.html)

extension ConversationStyle {
    /// The gap above a message sent 20 minutes to 2 hours after the one before it.
    static let timeGap = MsgrMetric.timeGapSpacing
    /// The gap above a day-and-time label (the artboard's separator: 10 pt column gap + 10 pt margin).
    static let timeLabelGap = MsgrMetric.timeGapLabelSpacing
    /// The label: muted, like the artboard's `var(--muted)`.
    static let timeLabelText = MsgrColor.muted

    /// The label's face (Hanken 600, 12 pt).
    static var timeLabelFont: Font {
        MsgrFont.scaled(MsgrFont.bodySemiBold, size: statusSize)
    }

    /// The message list's spacing: `topGaps(rows:)`'s kind gaps (unchanged) with the time rule layered over them, and
    /// the labels that rule asks for. System rows keep their kind gap, get no label and are never "the previous
    /// message" (they carry no display time). A labelled message has the label above it, `max(timeLabelGap, kind gap)`
    /// below what precedes (none above the very first element), and `bubbleGap` between the label and itself; any
    /// other message takes the larger of its kind gap and the time gap.
    static func messageListSpacing(
        rows: [ConversationRow],
        labelText: (Int64) -> String
    ) -> (topGaps: [ConversationRow.ID: CGFloat], labels: [ConversationRow.ID: ConversationTimeLabel]) {
        var gaps = topGaps(rows: rows)
        var labels: [ConversationRow.ID: ConversationTimeLabel] = [:]
        var previousSentAt: Int64?
        for (index, row) in rows.enumerated() where row.kind != .system {
            let kindGap = gaps[row.id] ?? 0
            let spacing = ConversationTimeGap.spacing(previousSentAt: previousSentAt, sentAt: row.timestamp)
            if spacing.showsLabel {
                labels[row.id] = ConversationTimeLabel(
                    text: labelText(row.timestamp),
                    gapAbove: index == 0 ? 0 : max(timeLabelGap, kindGap)
                )
                gaps[row.id] = bubbleGap
            } else {
                gaps[row.id] = max(kindGap, spacing.gapAbove)
            }
            previousSentAt = row.timestamp
        }
        return (gaps, labels)
    }
}
