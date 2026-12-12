import Foundation

/// MSGR-34.2-IOS: the message list's spacing, derived once per published row set.
extension ConversationModel {
    /// Sets `rowTopGaps` and `rowTimeLabels` from the current `rows` in one call (`ConversationStyle
    /// .messageListSpacing`), so the list's body never derives them. `@Observable` skips an assignment equal to the
    /// stored value, so a snapshot that changes no row republishes nothing (MSGR-4.13-IOS).
    func refreshRowSpacing() {
        let current = now()
        let spacing = ConversationStyle.messageListSpacing(rows: rows) { sentAt in
            timeLabels.label(for: Date(timeIntervalSince1970: TimeInterval(sentAt) / 1000), now: current)
        }
        rowTopGaps = spacing.topGaps
        rowTimeLabels = spacing.labels
    }
}
