import SwiftUI

/// MSGR-21.5-IOS: the "New messages" pill shown while reading history (design/msgr/MessageMotion.dc.html, "Not
/// animated": messages arriving while scrolled up show a "New messages" pill instead of moving the list). Everything
/// here is pure, so the counting, the copy and the arrival decision are pinned by `ConversationPresenterTests` on
/// macOS; `ConversationNewMessagesFollow` only feeds it.
public extension ConversationPresenter {
    /// How many received messages arrived since the reader left the bottom of the list. It counts only while the
    /// reader is away from the bottom and is cleared there, so counting restarts at 0 each time the reader leaves.
    struct NewMessages: Equatable, Sendable {
        public private(set) var count = 0

        public init() {}

        /// `incomingCount` received rows were appended; they count only while the list is not at its newest message.
        public mutating func arrived(_ incomingCount: Int, isAtBottom: Bool) {
            guard !isAtBottom, incomingCount > 0 else { return }
            count += incomingCount
        }

        /// The reader reached the bottom (by scrolling, by the pill's tap, or by a follow): nothing is new any more.
        public mutating func cleared() {
            count = 0
        }
    }

    /// What a change of the list's last row means for the scroll position.
    enum Arrival: Equatable, Sendable {
        /// The rows loaded for the first time (opening the conversation): land at the newest row, count nothing.
        case initial
        /// Scroll to the newest row as MSGR-4.11-IOS does (a sent message, anything at the bottom, a removal).
        case follow
        /// Received while reading history: add the rows without motion and count `incoming` new messages.
        case stay(incoming: Int)
    }

    /// Decides a change of the last row from `previousLastID` to the last of `rows`. Only rows appended after the
    /// previous last row count, and only received ones; a list whose new last row is sent (or a system row) follows,
    /// as does every change at the bottom. `isAtBottom` must be read BEFORE the grown content is sampled.
    static func arrival(previousLastID: String?, rows: [ConversationRow], isAtBottom: Bool) -> Arrival {
        guard let previousLastID, let last = rows.last, last.id != previousLastID else { return .initial }
        guard !isAtBottom, last.kind == .incoming,
              let index = rows.lastIndex(where: { $0.id == previousLastID })
        else { return .follow }
        let incoming = rows[rows.index(after: index)...].filter { $0.kind == .incoming }.count
        return .stay(incoming: incoming)
    }

    /// The pill's copy: nil (hidden) at 0, "1 new message", "N new messages".
    static func newMessagesText(count: Int) -> String? {
        switch count {
        case ..<1: nil
        case 1: "1 new message"
        default: "\(count) new messages"
        }
    }

    /// What VoiceOver announces for the pill (the MSGR-4.17-IOS `typingAnnouncement` pattern): its copy when it appears
    /// or its count changes; nothing when it goes or stays the same.
    static func newMessagesAnnouncement(previous: String?, current: String?) -> String? {
        current == previous ? nil : current
    }

    /// The pill's announcement as VoiceOver speaks it: POLITE (`.low`), so it waits for the speech in progress
    /// instead of cutting it off as each new message changes the count (the system default interrupts).
    static func newMessagesSpeech(_ announcement: String) -> AttributedString {
        var speech = AttributedString(announcement)
        speech.accessibilitySpeechAnnouncementPriority = .low
        return speech
    }
}
