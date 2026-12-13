import Foundation
import MsgrStorage

/// The send half of the screenshot policy (MSGR-33.10-IOS, docs/content-schema.md "Screenshot policy").
public extension MessageSender {
    /// Sets this account's requirement of `conversationID`'s peer to `on` and tells the peer: stores it (stamped, so a
    /// stale copy from another own device never undoes it), submits
    /// `{"blockScreenshotters":…,"kind":"screenshotPolicy","timestamp":…,"v":1}` to every device of the peer, then
    /// sends the own-device `sentSync` copy to this account's other devices (best effort, like every sync).
    ///
    /// The local change is kept when the submission fails (it is this device's setting; every later text carries it
    /// again while it is on, so the peer relearns it) and the failure is thrown so the screen can say so.
    ///
    /// A policy is a message to the peer, so a pending request or a blocked chat refuses it
    /// (`.conversationNotAccepted`) before anything is written or sent.
    func sendScreenshotPolicy(conversationID: String, on: Bool) async throws(MessageSendFailure) {
        let recipient = try acceptedRecipient(conversationID)
        let requested = nextTimestamp()
        let timestamp = try storage {
            try messages.setOwnScreenshotRequirement(conversationID: conversationID, on: on, timestamp: requested)
        }
        let document = ContentDocument.screenshotPolicy(blockScreenshotters: on, timestamp: timestamp)
        try await submit(document, timestamp: timestamp, to: recipient)
        await syncSent(document, to: recipient, timestamp: timestamp)
    }
}

extension MessageSender {
    /// Whether this account currently requires `conversationID`'s peer to block screenshots: what a 1:1 text then
    /// carries as `blockScreenshotters: true`, read at send time.
    func screenshotRequirementForText(conversationID: String) throws(MessageSendFailure) -> Bool {
        try storage { try messages.ownScreenshotRequirement(conversationID: conversationID) }
    }
}
