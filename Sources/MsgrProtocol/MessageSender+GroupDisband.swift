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
/// - The two halves run concurrently (MSGR-11.232-IOS): a slow member copy never holds the own copy back, and the call
///   returns once both finished, so the caller's wipe still follows every send.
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
        // MSGR-11.232-IOS: the own copy runs alongside the member fan-out, never queued behind it.
        async let memberFailures = fanOut(document, to: others)
        var ownFailure: MessageSendFailure?
        if own != nil {
            do throws(MessageSendFailure) {
                _ = try await submitSync(encoded: document.encoded(), timestamp: timestamp, envelopeType: nil)
            } catch {
                ownFailure = error
            }
        }
        var failures = await memberFailures
        if let own, let ownFailure {
            failures[own] = ownFailure
        }
        return failures
    }
}
