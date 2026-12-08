import Foundation

/// The send half of the admin's disband (MSGR-33.4-IOS, docs/content-schema.md "Group disband"): after
/// `DELETE /groups/{id}` answered 204, ONE `groupDisband` document goes 1:1 — ordinary session encryption, each entry
/// keeping its own `prekey` / `ciphertext` type, one `PUT /messages/{aci}` per aci — to every device of every member
/// on the last-known roster except this sending device, this account's own other devices included.
///
/// Invariants:
/// - The other members go through `fanOut` (every aci attempted, at most `fanOutWidth` in flight, one 409 / 410
///   retry each); the own copy goes through `submitSync` UNtyped, so it reaches only `otherOwnDevices` — never this
///   device — and an account with no other device sends no own-aci batch at all.
/// - Never stored: no message row, no conversation, no message request. A failed copy never fails the disband (the
///   relay already deleted the group, so every member also wipes on its next 404); the failures are returned for
///   tests, never thrown or logged.
extension MessageSender {
    /// Sends `groupDisband` for `groupID` to `roster` (acis; this account's own aci routes to its other devices).
    /// Returns the failures by aci (empty = every copy was accepted).
    @discardableResult
    func sendGroupDisband(groupID: String, roster: [String]) async -> [String: MessageSendFailure] {
        let timestamp = nextTimestamp()
        let document = ContentDocument.groupDisband(groupId: groupID.lowercased(), timestamp: timestamp)
        let own = client.credential?.aci.lowercased()
        let others = Self.unique(roster).filter { $0 != own }
        var failures = await fanOut(document, to: others)
        if let own {
            do throws(MessageSendFailure) {
                _ = try await submitSync(encoded: document.encoded(), timestamp: timestamp, envelopeType: nil)
            } catch {
                failures[own] = error
            }
        }
        return failures
    }
}
