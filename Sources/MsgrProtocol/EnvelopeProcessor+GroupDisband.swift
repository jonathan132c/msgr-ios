import Foundation
import LibSignalClient
import MsgrAPI
import MsgrStorage

/// Receives the group disbands `EnvelopeProcessor` recorded (MSGR-33.15-IOS). Production: the shell's `GroupWiper`.
public protocol GroupDisbandHandling: Sendable {
    /// Called once per committed `groupDisband` envelope, before the caller acks it, inside the delivery FIFO gate — so
    /// it must return promptly: the `GET /groups/{id}` confirmation runs on the handler's own task.
    func disbandReceived(groupID: String) async
}

/// The receive half of the group disband (MSGR-33.15-IOS, docs/content-schema.md "Group disband").
///
/// A `groupDisband` document is only a hint: it is recorded as pending (`group_disband_pending`) and its guid marked
/// processed in the decrypting transaction — no message row, no conversation, no message request, no notification, so
/// it never touches the sender's 1:1 chat — and handed to `disbandHandler` after commit, which confirms with
/// `GET /groups/{id}` and wipes only on 404. Recording it (rather than leaving the envelope unacked to retry) is
/// required: the decrypt already advanced the ratchet, so a redelivered copy could never be decrypted again.
public extension EnvelopeProcessor {
    /// Installs where recorded disbands go. Without one (the Notification Service Extension, a UI-test launch) the
    /// pending row alone stays, confirmed by the app's next connect (`GroupWiper.retryPending`).
    func setDisbandHandler(_ handler: (any GroupDisbandHandling)?) {
        disbandHandler = handler
    }
}

extension EnvelopeProcessor {
    /// `settledBeforeRouting`'s disband step for a 1:1 envelope, inside its transaction (`context`): nil for any other
    /// document.
    func groupDisband(
        _ document: ContentDocument,
        envelope: IncomingEnvelope,
        receivedAt: Int64,
        context: StoreContext
    ) throws -> Decrypted? {
        guard case let .groupDisband(groupID, _) = document else { return nil }
        try messages.markProcessed(guid: envelope.guid, receivedAt: receivedAt, context: context)
        if try messages.isGroupWiped(groupID, context: context) {
            return .wipedGroup
        }
        // Only an active member of a group this device holds may start a confirmation; any other hint is dropped
        // guid-only and announce-free (no GET, no pending row, no tombstone).
        guard try messages.isActiveGroupMember(envelope.sourceAci, groupID: groupID, context: context) else {
            return .wipedGroup
        }
        try messages.recordGroupDisbandPending(groupID, receivedAt: receivedAt, context: context)
        return .handOff(.groupDisbandConfirm(groupID: groupID))
    }
}
