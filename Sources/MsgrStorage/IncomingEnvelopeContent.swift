import Foundation
import MsgrCore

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
    /// The text carried `blockScreenshotters: true` (MSGR-33.10-IOS): the sender's requirement is re-learned.
    var blockScreenshotters = false
}

/// One incoming attachment message (MSGR-5.5-IOS) as `MessageStore.apply` stores it.
struct IncomingAttachment {
    let timestamp: Int64
    /// The optional caption.
    let body: String?
    let attachments: [NewAttachment]
    /// The sender's timer (MSGR-5.3-IOS), or nil.
    let expireTimerSeconds: Int?

    /// A picked video expires from send even before a read. A sender clock ahead of ours cannot extend its lifetime.
    func expiry(receivedAt: Int64) -> Int64? {
        guard let seconds = attachments.expireAfterSendSeconds else { return nil }
        let shorter = DisappearingTimer.isOn(expireTimerSeconds) ? min(expireTimerSeconds ?? seconds, seconds) : seconds
        let deadline = min(timestamp, receivedAt).addingReportingOverflow(Int64(shorter) * 1000)
        return deadline.overflow ? Int64.max : deadline.partialValue
    }
}

extension [NewAttachment] {
    var expireAfterSendSeconds: Int? {
        compactMap { attachment in
            guard attachment.contentType.lowercased().hasPrefix("video/"), !attachment.viewOnce,
                  let seconds = attachment.expireAfterSendSeconds, (1 ... DisappearingTimer.day).contains(seconds)
            else { return nil }
            return seconds
        }.min()
    }
}

/// Thrown inside `MessageStore.apply`'s transaction to roll it back when the guid is taken.
struct DuplicateEnvelope: Error {}
