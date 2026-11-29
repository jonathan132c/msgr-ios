import Foundation
import MsgrCore
import MsgrStorage

/// MSGR-21.2-IOS: the pending send is visible in the same synchronous update that clears the composer. Its local
/// identity is passed through the messaging seam to storage, so later snapshots update that row without a second
/// insertion or entrance. MessageMotion.dc.html's send-in starts on the send clock, even while messaging is delayed.
extension ConversationModel {
    /// Reserves the send's row identity and publishes its pending row and `.send` entrance synchronously, before
    /// send() clears the draft (one state update). Nil: the adapter stores no outgoing row (a fixture command).
    func publishPendingText(body: String, card: LinkPreviewDraft?) -> String? {
        guard let messageID = messaging.outgoingTextID(for: body, linkPreview: card) else { return nil }
        let previous = rows
        let row = pendingText(id: messageID, body: body, quote: quote, card: card)
        pendingTextRows.append(row)
        rows.append(row)
        rowTopGaps = ConversationStyle.topGaps(rows: rows)
        motion.pendingSends += 1
        recordEntrances(previous: previous, typingBefore: typingText)
        return messageID
    }

    /// A refusal before storage removes only that send's provisional row; a network failure keeps a stored pending
    /// row, including when its observation has not arrived yet. Never clears a newer draft or another send's row.
    /// The stored check reads the store OFF the main actor (the `deleteForMe` pattern), so a failed send never waits
    /// on the shared serial database queue on the UI thread.
    func removeUnstoredText(_ messageID: String?) async {
        guard let messageID, pendingTextRows.contains(where: { $0.id == messageID }) else { return }
        let store = store
        let conversationID = conversationID
        let isStored = await Task.detached {
            (try? store?.snapshot(conversationID: conversationID))?.messages.contains { $0.id == messageID } == true
        }.value
        // The observation may have reconciled the row while the read ran.
        guard !isStored, pendingTextRows.contains(where: { $0.id == messageID }) else { return }
        pendingTextRows.removeAll { $0.id == messageID }
        rows.removeAll { $0.id == messageID }
        rowTopGaps = ConversationStyle.topGaps(rows: rows)
        rowEntrances.removeValue(forKey: messageID)
        settleMotion()
    }

    /// Formats the pending text through the same presenter and preview rules as a stored row, keeping the quote
    /// before send() clears it. No timestamp, status or transport identity is invented on the wire.
    func pendingText(id: String, body: String, quote: QuoteDraft?, card: LinkPreviewDraft?) -> ConversationRow {
        let timestamp = Int64((now().timeIntervalSince1970 * 1000).rounded())
        var row = ConversationRow(
            id: id,
            kind: .outgoing,
            text: body,
            enlargedEmojiCount: ConversationPresenter.enlargedEmojiCount(in: body),
            caption: ConversationPresenter.statusLine(time: presenter.time(timestamp), status: nil),
            quoteAuthor: quote?.author,
            quoteText: quote?.text,
            action: nil,
            isSafetyNumberChange: false,
            timestamp: timestamp
        )
        if let card, let hostname = LinkPreviewRules.displayHost(card.url.absoluteString) {
            row.linkPreview = LinkPreviewCardContent(
                url: card.url,
                hostname: hostname,
                title: LinkPreviewRules.boundedTitle(card.title),
                description: LinkPreviewRules.boundedDescription(card.description),
                thumbnailPosition: nil
            )
        }
        return row
    }

    /// Unrelated or already queued snapshots retain sends not stored yet. Only the exact reserved ID reconciles a
    /// pending row, so repeated bodies and concurrent sends cannot consume one another. Never sort stored display
    /// rows (system rows have no display timestamp): interleave pending sends using the snapshot's real timestamps.
    func reconcilePendingTexts(with snapshot: ConversationSnapshot) -> [ConversationRow] {
        let stored = presenter.rows(for: snapshot, now: Int64(now().timeIntervalSince1970 * 1000))
        let ids = Set(stored.map(\.id))
        pendingTextRows.removeAll { ids.contains($0.id) }
        guard !pendingTextRows.isEmpty else { return stored }
        var pending = pendingTextRows.sorted { $0.timestamp < $1.timestamp }[...]
        var merged: [ConversationRow] = []
        for (message, row) in zip(snapshot.messages, stored) {
            while let next = pending.first, next.timestamp < message.timestamp {
                merged.append(next)
                pending.removeFirst()
            }
            merged.append(row)
        }
        merged.append(contentsOf: pending)
        return merged
    }
}
