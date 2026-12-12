import CoreGraphics

/// MSGR-34.2-IOS: the space a message gets above it from the time since the message before it. Pure: two sent times in
/// ms-epoch in, the gap and whether a day-and-time label goes above out. It has no row kind, so it applies to every
/// message (incoming and outgoing, text, photo, file, voice, view-once) alike.
///
/// - under 20 minutes: the default bubble gap (MSGR-4.14-IOS), no label;
/// - 20 minutes up to and including 2 hours: `timeGap` (12 pt), no label;
/// - more than 2 hours (strictly), and the first message of a conversation: `timeLabelGap` (20 pt), above a label.
enum ConversationTimeGap {
    /// From this long the gap above a message widens (20 minutes).
    static let widerGapAfter: Int64 = 20 * 60000
    /// Past this long (strictly) the gap carries a label (2 hours).
    static let labelAfter: Int64 = 2 * 3_600_000

    /// The gap above a message and whether a label sits there.
    struct Spacing: Equatable, Sendable {
        let gapAbove: CGFloat
        let showsLabel: Bool
    }

    /// `previousSentAt` is nil for the first message of the conversation. A negative difference (clock skew, a pending
    /// row stamped before a stored one) is the default gap with no label.
    static func spacing(previousSentAt: Int64?, sentAt: Int64) -> Spacing {
        guard let previousSentAt else {
            return Spacing(gapAbove: ConversationStyle.timeLabelGap, showsLabel: true)
        }
        let elapsed = sentAt - previousSentAt
        if elapsed > labelAfter {
            return Spacing(gapAbove: ConversationStyle.timeLabelGap, showsLabel: true)
        }
        if elapsed >= widerGapAfter {
            return Spacing(gapAbove: ConversationStyle.timeGap, showsLabel: false)
        }
        return Spacing(gapAbove: ConversationStyle.bubbleGap, showsLabel: false)
    }
}
