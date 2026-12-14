import Foundation

/// What `AccountStatePublisher` needs from the own-device fan-out (MSGR-32.4-IOS): send one account-state document to
/// the account's other devices, and name this account and the next change timestamp. `MessageSender` is the only
/// production conformer; the seam lets the DEBUG UI-test stub record WHAT would have been sent without a relay.
///
/// Invariants: an implementation never throws or logs; `syncAccountState` reports `.sent` only after the relay accepted
/// the batch, `.notNeeded` only when there is genuinely no other device, and `.failed` for everything else, so a queued
/// publication is kept until it is `.sent` (or truly `.notNeeded`).
public protocol AccountStateSyncing: Sendable {
    /// Sends `state` to this account's other devices.
    func syncAccountState(_ state: ContentDocument.AccountState) async -> MessageSender.SyncOutcome
    /// This account's aci (lowercased), or nil without a credential.
    func ownAci() async -> String?
    /// A strictly increasing timestamp for the next account-state change.
    func accountStateTimestamp() async -> Int64
}

extension MessageSender: AccountStateSyncing {}
