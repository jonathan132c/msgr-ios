import Foundation

/// Where one envelope came from, as `MessageStore.apply` records it.
struct EnvelopeSource {
    let guid: String
    /// The sender's aci, lowercased.
    let aci: String
    let deviceId: Int
    /// ms-epoch.
    let receivedAt: Int64
}

/// One incoming text's fields, as `MessageStore.apply` writes them.
struct IncomingText {
    let timestamp: Int64
    let body: String
    let quote: QuoteReference?
    /// The sender's shared profile key (MSGR-2.9-IOS), when the document carried one.
    let profileKey: Data?
    /// The sender's timer (MSGR-5.3-IOS), or nil.
    let expireTimerSeconds: Int?
    /// The text's link-preview card (MSGR-5.13-IOS), or nil.
    var linkPreview: NewLinkPreview?
    /// The story of this account's the text replies to (MSGR-23.6-IOS), or nil.
    var story: InteractionTarget?
}

/// One incoming attachment message (MSGR-5.5-IOS) as `MessageStore.apply` stores it.
struct IncomingAttachment {
    let timestamp: Int64
    /// The optional caption.
    let body: String?
    let attachments: [NewAttachment]
    /// The sender's timer (MSGR-5.3-IOS), or nil.
    let expireTimerSeconds: Int?
}

/// Thrown inside `MessageStore.apply`'s transaction to roll it back when the guid is taken.
struct DuplicateEnvelope: Error {}
