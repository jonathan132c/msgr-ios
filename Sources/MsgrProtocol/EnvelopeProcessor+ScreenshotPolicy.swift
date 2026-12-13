import Foundation
import LibSignalClient
import MsgrAPI
import MsgrStorage

/// The receive half of the screenshot policy (MSGR-33.10-IOS, docs/content-schema.md "Screenshot policy").
///
/// A `screenshotPolicy` is applied inside the decrypting transaction, together with its guid — no conversation, no
/// message request, no notification; the only row is MSGR-33.17-IOS's untyped system row, written by the store in that
/// same transaction and only when the stored requirement changes — and reported as `.screenshotPolicyApplied`, which
/// `DeliveryCoordinator.isUnannounced` treats as announce-free (so the extension never shows the relay's original alert
/// for it, and no lookup announces the row). Only a 1:1 `prekey` / `ciphertext` envelope from a peer counts; a blocked
/// sender never gets this far (`settledBeforeRouting` records only its guid first). Anywhere else (a group envelope, a
/// `typing` / `call` envelope, a bare document in an own `sync`) it keeps its ordinary routing.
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
    /// MSGR-33.17-IOS: a GROUP copy (`groupSentSync`) of one is this account's admin change of that group's
    /// `blockScreenshotters`, so this device shows the "You …" row (`applyOwnGroupScreenshotPolicySync`).
    func ownScreenshotPolicySync(
        _ document: ContentDocument,
        envelope: IncomingEnvelope,
        receivedAt: Int64,
        context: StoreContext
    ) throws -> Decrypted? {
        if case let .groupSentSync(groupID, _, .screenshotPolicy(blocks, timestamp)) = document {
            try messages.applyOwnGroupScreenshotPolicySync(
                groupID: groupID,
                on: blocks,
                timestamp: timestamp,
                guid: envelope.guid,
                receivedAt: receivedAt,
                context: context
            )
            return .screenshotPolicy
        }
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
