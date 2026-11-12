import Foundation

/// One entrance `MessageMotion.plan` decided: which row, which motion, and how long after the snapshot it starts.
struct PlannedEntrance: Equatable, Sendable {
    let rowID: String
    let kind: MessageMotion.Kind
    let delay: TimeInterval
}

/// What one snapshot's arrival animates (MSGR-21.2-IOS).
struct MessageEntrancePlan: Equatable, Sendable {
    /// The entering rows, in arrival (list) order.
    var entrances: [PlannedEntrance] = []
    /// How many of the composer's pending sends the plan's `.send` entrances took.
    var sendsConsumed = 0
    /// Whether the typing row fades out first (a receive arrived as the peer's typing ended in the same snapshot).
    var fadesTyping = false
}

extension MessageMotion {
    /// The most rows one snapshot animates; a larger burst's older rows are added at rest.
    static let maxBurstEntrances = 4

    /// Decides which rows of a new snapshot enter, and when — pure, so every "not animated" case of the ticket is its
    /// own test (`MessageEntrancePlanTests`).
    ///
    /// Only a row that is NEW since the previous snapshot and APPENDED after the last row that snapshot already had
    /// enters, and never a system row. So nothing enters when the conversation opens (`previous` nil: the first
    /// snapshot of an observation), when history loads (older rows arrive before it), on a status / receipt / edit
    /// change (no new id), when a row expires (a removal) or when a message lands in another conversation (the open
    /// one's rows are unchanged). Every new row — the composer's own send included — enters only if `isAtBottom` was
    /// true when it arrived (read BEFORE the grown content is sampled; the ticket's AC3), so a message received while
    /// reading history is added without motion (the new-messages pill, MSGR-21.5-IOS), and a message SENT from history
    /// is added at rest while MSGR-4.11-IOS's follow still scrolls the list to it. A row the composer just sent
    /// (`pendingSends`, taken in order by new outgoing rows) is consumed either way, so a later row never takes its
    /// `.send`.
    ///
    /// Several rows entering together start `stagger` (70 ms) apart, in order, at most `maxBurstEntrances` of them (the
    /// newest). When the peer's typing row goes in the
    /// same snapshot as a received row arrives (`typingCleared`, the live receive path clears it in the same
    /// transaction), it fades out first (`typingFadeDuration`) and every entrance starts after it.
    static func plan(
        previous: [ConversationRow]?,
        rows: [ConversationRow],
        isAtBottom: Bool,
        pendingSends: Int,
        typingCleared: Bool
    ) -> MessageEntrancePlan {
        guard let previous, !previous.isEmpty || !rows.isEmpty else { return MessageEntrancePlan() }
        let known = Set(previous.map(\.id))
        let appended: ArraySlice<ConversationRow>
        if previous.isEmpty {
            // An empty conversation's first message.
            appended = rows[...]
        } else if let anchor = rows.lastIndex(where: { known.contains($0.id) }) {
            appended = rows[rows.index(after: anchor)...]
        } else {
            // Not one earlier row is left: a reload, not an arrival.
            return MessageEntrancePlan()
        }
        var plan = MessageEntrancePlan()
        var kinds: [(String, Kind)] = []
        for row in appended where !known.contains(row.id) {
            switch row.kind {
            case .system:
                continue
            case .outgoing where plan.sendsConsumed < pendingSends:
                // The composer's own row: taken even from history (so a later row never takes it), but it enters
                // only at the newest message — AC3 rules out any entrance for a row that arrived in history.
                plan.sendsConsumed += 1
                if isAtBottom {
                    kinds.append((row.id, .send))
                }
            case .outgoing where isAtBottom:
                kinds.append((row.id, .send))
            case .incoming where isAtBottom:
                kinds.append((row.id, .receive))
            case .outgoing, .incoming:
                continue
            }
        }
        // A burst enters only its newest `maxBurstEntrances` rows; the older ones are added at rest, so neither the
        // last row's start nor the number of running timelines grows with the burst.
        let entering = kinds.suffix(maxBurstEntrances)
        plan.fadesTyping = typingCleared && entering.contains { $0.1 == .receive }
        let base = plan.fadesTyping ? typingFadeDuration : 0
        plan.entrances = entering.enumerated().map { index, entry in
            PlannedEntrance(rowID: entry.0, kind: entry.1, delay: base + stagger * Double(index))
        }
        return plan
    }
}
