import Foundation
import LibSignalClient
import MsgrAPI
import MsgrStorage

/// The receive half of lock feedback (MSGR-33.16-IOS, docs/content-schema.md "Lock feedback").
///
/// A `screenshotLock` is applied inside the decrypting transaction, together with its guid — no conversation, no
/// message request, no row, no unread count, no notification — and reported as `.screenshotLockApplied`, which
/// `DeliveryCoordinator.isUnannounced` treats as announce-free (so the extension never shows the relay's original alert
/// for it). The state is kept per SENDING DEVICE (`envelope.sourceDeviceId`): the newest timestamp of each device wins.
/// Only a 1:1 `prekey` / `ciphertext` envelope from a peer counts; a blocked sender never gets this far, and a group
/// envelope, a `sync` / `typing` / `call` / `story` envelope or one from this account's own aci records only its guid.
extension EnvelopeProcessor.Decrypted {
    /// The announce-free outcome of the two screenshot documents (a `screenshotPolicy`, or this ticket's lock report).
    var screenshotOutcome: IncomingApplyOutcome {
        if case .screenshotLock = self {
            return .screenshotLockApplied
        }
        return .screenshotPolicyApplied
    }
}

extension EnvelopeProcessor {
    /// `settledBeforeRouting`'s lock step for a 1:1 envelope, inside its transaction (`context`): nil for any other
    /// document or envelope type.
    func screenshotLock(
        _ document: ContentDocument,
        envelope: IncomingEnvelope,
        receivedAt: Int64,
        context: StoreContext
    ) throws -> Decrypted? {
        guard case let .screenshotLock(locked, timestamp) = document,
              ![Self.syncType, CallEnvelope.type, TypingEnvelope.type, Self.storyType].contains(envelope.type)
        else { return nil }
        let isOwn = envelope.sourceAci.lowercased() == localAci
        guard !isOwn, let deviceId = UInt32(exactly: envelope.sourceDeviceId) else {
            // A report "from ourselves" states nothing about a peer: only its guid is recorded.
            try messages.markProcessed(guid: envelope.guid, receivedAt: receivedAt, context: context)
            return .screenshotLock
        }
        try messages.applyScreenshotLockReport(
            peerAci: envelope.sourceAci,
            deviceId: deviceId,
            locked: locked,
            timestamp: timestamp,
            guid: envelope.guid,
            receivedAt: receivedAt,
            context: context
        )
        return .screenshotLock
    }
}
