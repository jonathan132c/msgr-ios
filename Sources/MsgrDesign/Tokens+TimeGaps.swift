import SwiftUI

/// The conversation's time gaps (MSGR-34.2-IOS, design/msgr/TimeGapsConversation.dc.html). Colours reuse `muted`, so
/// no new hex is spelled here. The roles live in `ConversationStyle+TimeGaps`.
public extension MsgrMetric {
    /// The gap above a message sent 20 minutes to 2 hours after the one before it (the ticket's 12 pt).
    static let timeGapSpacing: CGFloat = 12
    /// The gap above a day-and-time label, which follows a pause of over 2 hours (the artboard's separator: the
    /// column's 10 pt gap plus its 10 pt top margin).
    static let timeGapLabelSpacing: CGFloat = 20
}
