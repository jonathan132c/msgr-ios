import Foundation
import MsgrCore
import MsgrStorage

/// MSGR-5.7-IOS: the context menu's actions (react, reply, edit, pin, delete for me), the pinned banner and the
/// message-request / block actions. Every one goes through the `ConversationMessaging` seam (or, for Delete for me,
/// the local store); the observed snapshot then redraws the screen, so nothing here edits `rows` by hand.
public extension ConversationModel {
    // MARK: Context menu

    /// Reacts to `messageID` with `emoji`; choosing the emoji this user already reacted with takes it back.
    func react(messageID: String, emoji: String) {
        guard let row = rows.first(where: { $0.id == messageID }), row.kind != .system,
              composerMode != .messageRequest, composerMode != .blocked
        else { return }
        let remove = row.reactions.contains { $0.isMine && $0.emoji == emoji }
        run { messaging, conversationID in
            try await messaging.sendReaction(
                conversationID: conversationID,
                messageID: messageID,
                emoji: emoji,
                remove: remove
            )
        }
    }

    /// Whether the context menu offers Edit for `row`: this user's own text, under 24 h old, in an open chat.
    func canEdit(_ row: ConversationRow) -> Bool {
        composerMode == .compose && ConversationPresenter.isEditable(row, now: now())
    }

    /// Starts editing `messageID`: the composer takes its text, and Send replaces the body. MSGR-11.32-IOS: the unsent
    /// draft and pending quote are set aside first (only when no edit is already open, so switching from one edit to
    /// another never replaces them with the first edit's text) and come back on Cancel edit or Send.
    func beginEdit(messageID: String) {
        guard let row = rows.first(where: { $0.id == messageID }), canEdit(row) else { return }
        if editingMessageID == nil {
            stashedComposer = (draft, quote)
        }
        quote = nil
        editingMessageID = messageID
        draft = row.text
    }

    /// Leaves editing without sending; the draft and quote from before the edit come back (MSGR-11.32-IOS).
    func cancelEdit() {
        guard editingMessageID != nil else { return }
        editingMessageID = nil
        restoreStashedComposer()
    }

    /// Pins `messageID`, or unpins it when it is pinned.
    func togglePin(messageID: String) {
        guard let row = rows.first(where: { $0.id == messageID }), row.kind != .system,
              composerMode != .messageRequest, composerMode != .blocked
        else { return }
        let unpin = row.isPinned
        run { messaging, conversationID in
            try await messaging.sendPin(conversationID: conversationID, messageID: messageID, unpin: unpin)
        }
    }

    /// Delete for me: removes the message for this user; nothing is sent to the peer. MSGR-7.5-IOS: the store queues
    /// the deletion for this account's other devices in the same transaction (the shell's publisher sends it), so the
    /// screen still writes only the local store. The write runs off the main actor — the process shares one serial
    /// database queue, so an in-flight envelope apply would otherwise stall the tap.
    func deleteForMe(messageID: String) {
        interactionFailed = false
        chatBackgroundFailed = false
        guard let store else {
            interactionFailed = true
            return
        }
        Task { [weak self] in
            do {
                try await Task.detached { try store.deleteForMe(messageID: messageID) }.value
            } catch {
                self?.interactionFailed = true
            }
        }
    }

    /// The banner was tapped: returns the pinned message to scroll to, and advances the banner to the next pin.
    /// MSGR-11.32-IOS: a pinned message outside the loaded window ("Pinned message") has no row to scroll to, so the
    /// tap returns nil (the list is never asked to scroll to a dead id) and only advances the banner.
    @discardableResult
    func tapPinnedBanner() -> String? {
        guard let current = pinnedBanner, let snapshot else { return nil }
        pinnedIndex += 1
        pinnedBanner = presenter.pinnedBanner(for: snapshot, index: pinnedIndex)
        return rows.contains { $0.id == current.messageID } ? current.messageID : nil
    }

    /// Whether a tap on the banner does anything (MSGR-11.32-IOS): its message is loaded (the list scrolls to it), or
    /// there is another pin to advance to. A lone pin outside the loaded window leaves the banner disabled rather than
    /// a button that silently does nothing.
    var canTapPinnedBanner: Bool {
        guard let banner = pinnedBanner else { return false }
        return rows.contains { $0.id == banner.messageID } || (snapshot?.pinnedMessageIDs.count ?? 0) > 1
    }

    internal func sendEdit(messageID: String, body: String) {
        editingMessageID = nil
        restoreStashedComposer()
        sendFailed = false
        let messaging = messaging
        let conversationID = conversationID
        Task { [weak self] in
            do {
                try await messaging.sendEdit(conversationID: conversationID, messageID: messageID, body: body)
            } catch {
                self?.sendFailed = true
            }
        }
    }

    /// Puts back the draft and quote `beginEdit` set aside (an empty composer without one). A quote whose message is
    /// gone meanwhile is dropped, as a snapshot would drop it.
    private func restoreStashedComposer() {
        let stashed = stashedComposer
        if let quoted = stashed?.quote, rows.contains(where: { $0.id == quoted.messageID }) {
            quote = quoted
        }
        // Keep the stash through didSet so restoring it is not mistaken for typing over a pending draft read.
        draft = stashed?.draft ?? ""
        stashedComposer = nil
    }

    // MARK: Message requests and blocks

    /// Accept the request: the chat joins the list and the held delivery receipts go out.
    func acceptRequest() {
        runRequestAction { messaging, conversationID in
            try await messaging.acceptRequest(conversationID: conversationID)
        }
    }

    /// Block the peer (from the request sheet or the header menu).
    func block() {
        runRequestAction { messaging, conversationID in try await messaging.block(conversationID: conversationID) }
    }

    /// Unblock the peer (the blocked line's button).
    func unblock() {
        runRequestAction { messaging, conversationID in try await messaging.unblock(conversationID: conversationID) }
    }

    /// Report: block, delete the messages, keep the report on this device; the screen then says so.
    func report() {
        runRequestAction(success: ConversationPresenter.reportedText) { messaging, conversationID in
            try await messaging.report(conversationID: conversationID)
        }
    }

    /// Runs a fire-and-forget interaction; a throw sets `interactionFailed`. Like `deleteForMe`, it also clears a
    /// shown chat-background failure (MSGR-11.202-IOS), which used to share `interactionFailed`'s lifetime.
    private func run(_ body: @escaping @Sendable (any ConversationMessaging, String) async throws -> Void) {
        interactionFailed = false
        chatBackgroundFailed = false
        let messaging = messaging
        let conversationID = conversationID
        Task { [weak self] in
            do {
                try await body(messaging, conversationID)
            } catch {
                self?.interactionFailed = true
            }
        }
    }

    /// Runs a request action; `requestNotice` becomes `success` (or nil) when it completes, the failure text when it
    /// throws.
    private func runRequestAction(
        success: String? = nil,
        _ body: @escaping @Sendable (any ConversationMessaging, String) async throws -> Void
    ) {
        requestNotice = nil
        let messaging = messaging
        let conversationID = conversationID
        Task { [weak self] in
            do {
                try await body(messaging, conversationID)
                self?.requestNotice = success
            } catch {
                self?.requestNotice = ConversationPresenter.requestActionFailedText
            }
        }
    }
}
