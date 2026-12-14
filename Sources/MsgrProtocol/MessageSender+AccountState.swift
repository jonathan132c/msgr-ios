import Foundation
import MsgrStorage

/// The producer half of the linked-device account-state sync (MSGR-7.5-IOS, docs/linked-account-state.md): an
/// account-state document goes to this account's OTHER devices through the exact MSGR-7.3-IOS own-device fan-out
/// (`submitSync`: the `GET /devices` cache and refresh, the single 409 / 410 retry, the ghost-device refusal,
/// per-device LibSignalClient ciphertext in envelope type `sync`).
///
/// Invariants:
/// - It never fails the local change it follows: the change is already committed here. Its outcome is returned (to
///   the publisher and tests), never thrown or logged.
/// - Only account-wide changes are sent; the callers are the account-state writers (reaction / edit / pin / timer
///   sends, read state, held delivery receipts, block / unblock, and `AccountStatePublisher`'s queue).
public extension MessageSender {
    /// Sends `state` to this account's other devices, with its own timestamp as the batch timestamp.
    @discardableResult
    func syncAccountState(_ state: ContentDocument.AccountState) async -> SyncOutcome {
        let document = ContentDocument.accountState(state)
        do throws(MessageSendFailure) {
            return try await submitSync(encoded: document.encoded(), timestamp: state.timestamp) ? .sent : .notNeeded
        } catch {
            return .failed(error)
        }
    }

    /// One `readSync` per author for `rows` (the incoming messages this device just acknowledged), each named by its
    /// content timestamp.
    internal func syncMessageState(_ type: ReceiptType, rows: [UnreadIncoming], at timestamp: Int64) async {
        var order: [String] = []
        var byAuthor: [String: [Int64]] = [:]
        for row in rows {
            let author = row.senderAci.lowercased()
            if byAuthor[author] == nil {
                order.append(author)
            }
            byAuthor[author, default: []].append(row.timestamp)
        }
        for author in order {
            await syncAccountState(
                .readSync(timestamp: timestamp, type: type, authorAci: author, timestamps: byAuthor[author] ?? [])
            )
        }
    }

    /// This device's aci (lowercased), or nil without a credential.
    func ownAci() -> String? {
        try? localAddress().name
    }

    /// A strictly increasing timestamp for an account-state change (the same clock every document uses).
    func accountStateTimestamp() -> Int64 {
        nextTimestamp()
    }
}
