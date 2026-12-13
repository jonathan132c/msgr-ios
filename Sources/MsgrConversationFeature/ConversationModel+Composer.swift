import Foundation
import MsgrCore

/// The composer's draft and quote, kept outside the class body (its length limit; moved out of ConversationModel.swift
/// by MSGR-5.13-IOS).
public extension ConversationModel {
    /// The quote the composer will send, as the quote bar shows it (moved out of the class body by MSGR-4.26-IOS).
    struct QuoteDraft: Equatable, Sendable {
        public let messageID: String
        public let author: String
        public let text: String
    }

    /// Whether Send is offered instead of Record voice message: the draft has non-blank text.
    var canSend: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Quotes `messageID` in the next send (swipe right on a bubble). Ignored for a system row or an unknown id.
    func quote(messageID: String) {
        guard let row = rows.first(where: { $0.id == messageID }), row.isQuotable else { return }
        let author = row.kind == .outgoing ? ConversationPresenter.selfName : header.name
        quote = QuoteDraft(messageID: row.id, author: author, text: row.text)
    }

    /// Drops the pending quote (the quote bar's clear button).
    func clearQuote() {
        quote = nil
    }
}

/// Kept outside the class body (its length limit); the composer and the edit path both send typing through it. The
/// Verify safety number and Timer screen models live in `ConversationModel+Screens`.
extension ConversationModel {
    func sendTyping(_ action: TypingAction) {
        let messaging = messaging
        let conversationID = conversationID
        Task { try? await messaging.sendTyping(action, conversationID: conversationID) }
    }

    /// The draft changed: sends the throttled typing start / stop and re-arms the 5 s idle stop.
    func composerChanged() {
        // No typing indicator reaches a pending request or a blocked peer (MSGR-5.7-IOS), nor comes from restoring a
        // stored draft, which is not typing (MSGR-4.26-IOS).
        guard composerMode == .compose, !draftState.isRestoring else { return }
        let action = draft.isEmpty ? throttle.messageSent(at: now()) : throttle.composerChanged(at: now())
        if let action {
            sendTyping(action)
        }
        idleStop?.cancel()
        guard !draft.isEmpty else { return }
        let sleep = sleep
        idleStop = Task { [weak self] in
            guard await (try? sleep(.seconds(TypingThrottle.idleStop))) != nil, !Task.isCancelled, let self,
                  let action = throttle.tick(at: now()) else { return }
            sendTyping(action)
        }
    }
}
