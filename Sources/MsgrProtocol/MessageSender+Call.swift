import Foundation
import MsgrAPI
import MsgrStorage

/// The envelope type call signaling travels in (MSGR-8.3-IOS, MSGR-8.1-SERVER).
public enum CallEnvelope {
    public static let type = "call"
}

/// Call signaling (MSGR-8.3-IOS): one `call` content document per step, encrypted per device through the peer's
/// existing Signal session exactly like a text (canonical, padded, `signalEncrypt`, one 409 / 410 retry) and submitted
/// with envelope type `call`. Nothing is stored as a message row.
///
/// Invariants: a call step goes only to an ACCEPTED, unblocked direct conversation (`.conversationNotAccepted`
/// otherwise, nothing sent) — a pending message request or a blocked peer never learns a call was attempted. The
/// relay sees only ciphertext: the SDP, its DTLS fingerprint and every candidate are inside it. Nothing logs.
public extension MessageSender {
    /// The peer aci of `conversationID` when a call may be placed in it (accepted, unblocked, direct).
    func callPeer(conversationID: String) throws(MessageSendFailure) -> String {
        try acceptedRecipient(conversationID)
    }

    /// Encrypts `call` for every device of `aci` and submits it as one `call` batch.
    func sendCall(_ call: CallContent, to aci: String) async throws(MessageSendFailure) {
        let access = try storage { try messages.access(aci: aci) }
        guard let access, access.allowsReceiptsAndTyping else { throw .conversationNotAccepted }
        let timestamp = nextTimestamp()
        try await submit(
            encoded: ContentDocument.call(call).encoded(),
            timestamp: timestamp,
            to: aci,
            envelopeType: CallEnvelope.type
        )
    }

    /// Whether a call from (or to) `aci` may ring: its direct conversation exists, is accepted and unblocked.
    nonisolated func allowsCall(with aci: String) -> Bool {
        (try? messages.access(aci: aci))??.allowsReceiptsAndTyping ?? false
    }
}

extension OutgoingMessageBatch {
    /// The same ciphertexts with every entry's envelope type set to `type` (the `call` / `sync` envelopes).
    func retyped(_ type: String) -> OutgoingMessageBatch {
        OutgoingMessageBatch(
            timestamp: timestamp,
            messages: messages.map { message in
                OutgoingMessageBatch.Message(
                    destinationDeviceId: message.destinationDeviceId,
                    destinationRegistrationId: message.destinationRegistrationId,
                    type: type,
                    content: message.content
                )
            }
        )
    }
}
