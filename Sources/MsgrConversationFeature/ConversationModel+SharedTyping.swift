import Foundation
import MsgrCore
import MsgrStorage

/// MSGR-22.4-IOS: the typing row over the process's ONE typing state (`ConversationTypingObserving`), so the open
/// conversation and its chat-list row read the same entry. Kept outside the class body (its length limit).
///
/// - While a seam is installed the stored `typingSince` is ignored; the row shows the seam's typers ("Mara is typing"
///   for a direct chat, the group copy for a group) and clears when the state does — expiry is the state's, so no
///   15 s timer runs here.
/// - A peer's message that lands in a direct chat ends its typing; the state clears it after the commit, on its own
///   stream, so the snapshot carrying the message clears it here too (MSGR-21.2-IOS: the row fades out before the
///   bubble), and a value from before that message (`lastStartedAt` not after the clear) is not shown again.
extension ConversationModel {
    /// Shows or clears the typing row for the shared state, else the latest snapshot (scheduling the 15 s expiry).
    func refreshTyping() {
        typingExpiry?.cancel()
        typingExpiry = nil
        guard typingSource == nil else {
            typingText = sharedTypingText()
            return
        }
        guard let since = snapshot?.typingSince else {
            typingText = nil
            return
        }
        let start = Date(timeIntervalSince1970: TimeInterval(since) / 1000)
        let current = now()
        guard TypingThrottle.isIncomingVisible(since: start, now: current) else {
            typingText = nil
            return
        }
        typingText = ConversationPresenter.typingText(name: header.name)
        let remaining = max(TypingThrottle.incomingDisplay - current.timeIntervalSince(start), 0)
        let sleep = sleep
        typingExpiry = Task { [weak self] in
            guard await (try? sleep(.milliseconds(Int64((remaining * 1000).rounded(.up))))) != nil,
                  !Task.isCancelled
            else { return }
            self?.refreshTyping()
        }
    }

    /// Starts reading the shared typing state; no-op without a seam or while it runs.
    func startSharedTyping() {
        guard let typingSource, sharedTypingObservation == nil else { return }
        let stream = typingSource.typingUpdates(conversationID: conversationID)
        sharedTypingObservation = Task { [weak self] in
            for await typing in stream {
                guard !Task.isCancelled, let self else { return }
                receiveSharedTyping(typing)
            }
        }
    }

    /// Stops reading it (the screen went away); the next `start()` reads it afresh.
    func stopSharedTyping() {
        sharedTypingObservation?.cancel()
        sharedTypingObservation = nil
        sharedTyping = nil
        sharedTypingClearedAt = nil
    }

    /// Before `snapshot` replaces `previous`: a new incoming message in a direct chat ends the peer's typing.
    func clearSharedTypingForLandedMessage(previous: ConversationSnapshot?, snapshot: ConversationSnapshot) {
        guard typingSource != nil, sharedTyping != nil, !snapshot.isGroup, let previous else { return }
        let known = Set(previous.messages.map(\.id))
        let landed = snapshot.messages.contains {
            $0.direction == .incoming && $0.kind != .system && !known.contains($0.id)
        }
        guard landed else { return }
        sharedTyping = nil
        sharedTypingClearedAt = now()
    }

    /// The typing row's copy from the shared state, or nil (also before the first snapshot named the conversation, and
    /// while it is blocked: Report leaves the state's entry until its expiry).
    func sharedTypingText() -> String? {
        guard let sharedTyping, let snapshot, !snapshot.isBlocked else { return nil }
        if snapshot.isGroup {
            return ConversationPresenter.groupTypingText(firstNames: sharedTyping.firstNames)
        }
        return sharedTyping.firstNames.isEmpty ? nil : ConversationPresenter.typingText(name: header.name)
    }

    private func receiveSharedTyping(_ typing: ConversationTyping?) {
        if let typing, let cleared = sharedTypingClearedAt, typing.lastStartedAt <= cleared {
            return
        }
        guard typing != sharedTyping else { return }
        sharedTyping = typing
        refreshTyping()
    }
}

/// The read-receipt report, kept outside the class body (its length limit).
extension ConversationModel {
    /// Calls `conversationViewed` when visible, active and the unread set changed since the last call.
    func reportViewedIfNeeded() {
        guard isVisible, isAppActive, !isContentLocked, let snapshot,
              snapshot.requestState == .accepted, !snapshot.isBlocked
        else { return }
        let unread = Set(
            snapshot.messages
                .filter { $0.direction == .incoming && $0.kind == .text && $0.status != .read }
                .map(\.id)
        )
        guard !unread.isEmpty, unread != reportedUnread else { return }
        reportedUnread = unread
        let messaging = messaging
        let conversationID = conversationID
        Task { try? await messaging.conversationViewed(conversationID: conversationID) }
    }
}
