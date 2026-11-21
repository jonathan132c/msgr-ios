/// Why a send (a text, an attachment, a receipt or a typing indicator) did not reach the server. Payload-free on
/// purpose: no case
/// carries a body, an aci, a key or an underlying error description, so it can be shown or reported without leaking.
public enum MessageSendFailure: Error, Equatable, Sendable {
    /// The client carries no device credential, so there is no local address to send from.
    case missingCredential
    /// The conversation does not exist or has no peer to send to.
    case conversationNotFound
    /// The peer's identity key changed and the user has not re-trusted it; nothing was encrypted to it.
    case untrustedIdentity
    /// The peer has no device to send to (no session and the server served no bundle).
    case noDevices
    /// A served prekey bundle did not parse or did not verify; no session was started from it.
    case invalidBundle
    /// The server refused the device list again after the one retry a 409 / 410 earns.
    case deviceListRejected
    /// The request did not complete (offline, a non-2xx status other than 409 / 410, an undecodable response).
    case network
    /// The encrypted database could not be read or written.
    case storage
    /// LibSignalClient could not encrypt (or produced a message type the envelope cannot carry).
    case encryptionFailed
    /// MSGR-5.7-IOS: the conversation is a pending message request or its peer is blocked, so nothing (no reaction,
    /// edit or pin) may be sent to it until it is accepted / unblocked. Nothing was written or sent.
    case conversationNotAccepted
    /// MSGR-5.7-IOS: the message is not this device's own text, or its 24 h edit window has passed. Nothing was
    /// written or sent.
    case editNotAllowed
    /// The attachment's sealed size is over the server's 100 MiB cap (MSGR-5.5-IOS); nothing was requested.
    case attachmentTooLarge
    /// The server rate-limited the request (429): `retryAfter` seconds when it named a delay.
    case rateLimited(retryAfter: Int64?)
    /// The attachment could not be prepared (an undecodable image, an unreadable file) or its ciphertext was not
    /// accepted by the object store; the message was not sent.
    case attachmentUploadFailed
    /// MSGR-23.14-IOS: the story is not a valid story document (a background or font outside the shared vocabulary,
    /// a link that is not https); nothing was sent.
    case invalidStory
}

/// Why an incoming envelope could not be applied. Payload-free, like `MessageSendFailure`. A thrown envelope is NOT
/// recorded as processed. Since MSGR-4.7-IOS `EnvelopeProcessor.process` never throws `.decryptionFailed` (it records
/// an Undecryptable row instead); `DeliveryCoordinator` acks `.unsupportedEnvelopeType` / `.invalidEnvelope` after
/// `MessageStore.markProcessed` (poison) and leaves `.storage` / `.missingCredential` unacked for redelivery.
public enum EnvelopeFailure: Error, Equatable, Sendable {
    /// The envelope's type is neither `prekey` nor `ciphertext`.
    case unsupportedEnvelopeType
    /// The source aci or device id cannot form a protocol address.
    case invalidEnvelope
    /// LibSignalClient refused the ciphertext (a bad MAC, an unknown prekey, a replayed counter).
    case decryptionFailed
    /// The encrypted database could not be read or written.
    case storage
    /// The client carries no device credential, so there is no local address to decrypt to.
    case missingCredential
}
