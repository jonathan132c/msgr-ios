import Foundation
import LibSignalClient
import MsgrAPI
import MsgrStorage

/// The receive half of the screenshot policy (MSGR-33.10-IOS, docs/content-schema.md "Screenshot policy").
///
/// A `screenshotPolicy` is applied inside the decrypting transaction, together with its guid — no message row, no
/// conversation, no message request, no notification — and reported as `.screenshotPolicyApplied`, which
/// `DeliveryCoordinator.isUnannounced` treats as announce-free (so the extension never shows the relay's original alert
/// for it). Only a 1:1 `prekey` / `ciphertext` envelope from a peer counts; a blocked sender never gets this far
/// (`settledBeforeRouting` records only its guid first). Anywhere else (a group envelope, a `typing` / `call`
/// envelope, a bare document in an own `sync`) it keeps its ordinary routing.
extension EnvelopeProcessor {
    /// `settledBeforeRouting`'s policy step for a 1:1 envelope, inside its transaction (`context`): nil for any other
    /// document or envelope type.
    func screenshotPolicy(
        _ document: ContentDocument,
        envelope: IncomingEnvelope,
        receivedAt: Int64,
        context: StoreContext
    ) throws -> Decrypted? {
        guard case let .screenshotPolicy(blocks, timestamp) = document,
              ![Self.syncType, CallEnvelope.type, TypingEnvelope.type, Self.storyType].contains(envelope.type)
        else { return nil }
        if envelope.sourceAci.lowercased() == localAci {
            // A policy "from ourselves" outside `sync` states nothing about a peer: only its guid is recorded.
            try messages.markProcessed(guid: envelope.guid, receivedAt: receivedAt, context: context)
            return .screenshotPolicy
        }
        try messages.applyScreenshotPolicy(
            peerAci: envelope.sourceAci,
            on: blocks,
            timestamp: timestamp,
            guid: envelope.guid,
            receivedAt: receivedAt,
            context: context
        )
        return .screenshotPolicy
    }

    /// `syncContent`'s step for an own-device `sentSync` whose nested document is a `screenshotPolicy`: moves this
    /// account's OWN requirement of `destinationAci`'s chat when newer. Nil for any other document.
    func ownScreenshotPolicySync(
        _ document: ContentDocument,
        envelope: IncomingEnvelope,
        receivedAt: Int64,
        context: StoreContext
    ) throws -> Decrypted? {
        guard case let .sentSync(destinationAci, _, .screenshotPolicy(blocks, timestamp)) = document else { return nil }
        try messages.applyOwnScreenshotPolicySync(
            destinationAci: destinationAci,
            on: blocks,
            timestamp: timestamp,
            guid: envelope.guid,
            receivedAt: receivedAt,
            context: context
        )
        return .screenshotPolicy
    }
}
