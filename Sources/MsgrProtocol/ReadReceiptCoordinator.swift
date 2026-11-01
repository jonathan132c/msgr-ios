import Foundation
import MsgrStorage

/// Turns "the conversation is on screen and the app is active" into read state (MSGR-4.6-IOS): ONE read receipt per
/// sender listing every unread incoming timestamp, then the rows marked read.
///
/// Invariants:
/// - With Read receipts off (`MessageSender`'s preferences) nothing is submitted, but the rows are still marked read
///   here, so the local unread state clears either way.
/// - A sender whose receipt could not be submitted keeps its rows unread, so the next view retries; the first such
///   failure is rethrown after the rest are marked.
/// - MSGR-5.7-IOS: while the conversation is a pending message request or its peer is blocked, viewing it does
///   NOTHING — no receipt is submitted and no row is marked read — so Accept can still send the held delivery receipts
///   and the next view the read receipts.
/// - Marking a row read starts its disappearing-message countdown at the sender's clock's now (MSGR-5.3-IOS).
/// - MSGR-7.5-IOS: the rows marked read are also synced to this account's other devices (`readSync`).
/// - Nothing here logs.
public struct ReadReceiptCoordinator: Sendable {
    let messages: MessageStore
    let sender: MessageSender

    public init(messages: MessageStore, sender: MessageSender) {
        self.messages = messages
        self.sender = sender
    }

    /// Sends the read receipts for `conversationID`'s unread incoming texts and marks them read. Returns how many
    /// receipts were submitted (0 when nothing was unread or Read receipts is off).
    @discardableResult
    public func conversationViewed(conversationID: String) async throws(MessageSendFailure) -> Int {
        guard let unread = try viewableUnread(conversationID) else { return 0 }
        var bySender: [String: [UnreadIncoming]] = [:]
        var order: [String] = []
        for message in unread {
            if bySender[message.senderAci] == nil {
                order.append(message.senderAci)
            }
            bySender[message.senderAci, default: []].append(message)
        }
        var submitted = 0
        var read: [String] = []
        var firstFailure: MessageSendFailure?
        for aci in order {
            let rows = bySender[aci] ?? []
            do throws(MessageSendFailure) {
                if try await sender.sendReceipt(.read, timestamps: rows.map(\.timestamp), to: aci) {
                    submitted += 1
                }
                read += rows.map(\.id)
            } catch {
                firstFailure = firstFailure ?? error
            }
        }
        if firstFailure == nil || !read.isEmpty {
            // The read time starts each disappearing message's countdown (MSGR-5.3-IOS), receipts on or off.
            let readAt = Int64(clamping: sender.clock.nowMilliseconds)
            do {
                try messages.markRead(conversationID: conversationID, messageIDs: read, readAt: readAt)
            } catch {
                throw .storage
            }
            // MSGR-7.5-IOS: the account's other devices mark the same rows read (a `readSync`, Read receipts on or
            // off — it is this account's own state, never a receipt to the peer). It never fails the view.
            let readIDs = Set(read)
            await sender.syncMessageState(.read, rows: unread.filter { readIDs.contains($0.id) }, at: readAt)
        }
        if let firstFailure {
            throw firstFailure
        }
        return submitted
    }

    /// The unread incoming texts a view may report, or nil when nothing may be reported: the conversation is unknown,
    /// a pending message request, or blocked (MSGR-5.7-IOS).
    private func viewableUnread(_ conversationID: String) throws(MessageSendFailure) -> [UnreadIncoming]? {
        do {
            guard try messages.access(conversationID: conversationID).allowsReceiptsAndTyping else { return nil }
            return try messages.unreadIncoming(conversationID: conversationID)
        } catch MsgrStorageError.conversationNotFound {
            return nil
        } catch {
            throw .storage
        }
    }
}
