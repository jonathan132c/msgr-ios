import Foundation
import LibSignalClient
import MsgrAPI
import MsgrStorage

/// One own device's request for the linked-device initial state (MSGR-7.4-IOS), as `EnvelopeProcessor` hands it on:
/// which device of THIS account asked (the relay-stamped source device id of an envelope the processor already bound
/// to this account's own aci and identity key) and the request's own timestamp.
public struct IncomingSnapshotRequest: Equatable, Sendable {
    public let sourceDeviceId: Int
    public let timestamp: Int64

    public init(sourceDeviceId: Int, timestamp: Int64) {
        self.sourceDeviceId = sourceDeviceId
        self.timestamp = timestamp
    }
}

/// Receives the linked-state requests `EnvelopeProcessor` decrypted (MSGR-7.4-IOS). Production:
/// `LinkedStateSnapshotCoordinator`, installed by the shell's composition root.
public protocol SnapshotRequestHandling: Sendable {
    /// Called once per committed request envelope, before the caller acks it, inside the delivery FIFO gate — so it
    /// must return promptly: any network work (the roster read, the chunk sends) runs on the handler's own task.
    func receive(_ request: IncomingSnapshotRequest) async
}

/// One chunk of the primary's linked-state response, as `EnvelopeProcessor` hands it on (MSGR-32.13-IOS): only ever
/// from the account's device 1, inside a `sync` envelope bound to this account's own aci and identity key.
public struct IncomingSnapshotChunk: Equatable, Sendable {
    public let chunk: ContentDocument.SnapshotChunk

    public init(chunk: ContentDocument.SnapshotChunk) {
        self.chunk = chunk
    }
}

/// Receives the linked-state chunks `EnvelopeProcessor` decrypted on a linked device (MSGR-32.13-IOS). Production:
/// `LinkedStateImporter`, installed by the shell's composition root for a device id >= 2.
public protocol SnapshotChunkHandling: Sendable {
    /// Called once per committed chunk envelope, before the caller acks it, inside the delivery FIFO gate.
    func receive(_ chunk: IncomingSnapshotChunk) async
}

/// What a committed envelope hands off instead of writing a message row: a call step (MSGR-8.3-IOS), an own
/// device's linked-state request (MSGR-7.4-IOS), the primary's linked-state chunk (MSGR-32.13-IOS) or a group disband
/// to confirm (MSGR-33.15-IOS).
enum HandOff: Equatable, Sendable {
    case call(CallContent)
    case snapshotRequest(timestamp: Int64)
    case snapshotChunk(ContentDocument.SnapshotChunk)
    case groupDisbandConfirm(groupID: String)

    /// What `process` reports once the hand-off ran.
    var outcome: IncomingApplyOutcome {
        if case let .groupDisbandConfirm(groupID) = self {
            return .groupDisbandRecorded(groupID: groupID)
        }
        return .ignored
    }
}

/// Own-device `sync` content and the hand-offs (MSGR-7.3-IOS / MSGR-7.4-IOS), kept apart from EnvelopeProcessor.swift
/// for its file length limit.
///
/// A `snapshotRequest` is honoured ONLY inside a `sync` envelope — which `process` accepts only from this account's own
/// aci, and only when the sender's identity key equals this device's (`syncCiphertext` before decrypting, the session's
/// after) — so a foreign, spoofed or ghost device's request never reaches the handler. Its guid alone is recorded in
/// the decrypting transaction (no message row) and the request goes to `snapshotHandler` after the commit. Anywhere
/// else (a `prekey` / `ciphertext` envelope from anyone) it is an Unsupported row like any unknown kind.
///
/// A `snapshotChunk` (MSGR-32.13-IOS) is handed to `snapshotChunkHandler` ONLY when the relay-stamped source device is
/// 1 and this device is not (so the phone itself never imports and another linked device's chunk is never honoured);
/// in any other case, like any other non-`sentSync` content in a `sync` envelope, it is only recorded.
public extension EnvelopeProcessor {
    /// Installs where linked-state requests go. Without one (a UI-test launch, a linked device) they are recorded and
    /// acked, and nothing is sent.
    func setSnapshotHandler(_ handler: (any SnapshotRequestHandling)?) {
        snapshotHandler = handler
    }

    /// Installs where the primary's linked-state chunks go (MSGR-32.13-IOS). Without one they are recorded and acked.
    func setSnapshotChunkHandler(_ handler: (any SnapshotChunkHandling)?) {
        snapshotChunkHandler = handler
    }
}

extension EnvelopeProcessor {
    /// What an own-device `sync` envelope's decrypted `document` means, inside its transaction (`context`). `process`
    /// already refused a `sync` from any other aci, before decrypting.
    func syncContent(
        _ document: ContentDocument,
        envelope: IncomingEnvelope,
        receivedAt: Int64,
        context: StoreContext
    ) throws -> Decrypted {
        // MSGR-33.10-IOS: another own device's screenshot-policy copy moves this account's OWN requirement.
        if let policy = try ownScreenshotPolicySync(
            document, envelope: envelope, receivedAt: receivedAt, context: context
        ) {
            return policy
        }
        // MSGR-7.5-IOS: an account-state change applies in this same transaction (EnvelopeProcessor+AccountState).
        if let synced = Self.sentSyncContent(document) ?? Self.accountStateContent(document) {
            return .content(synced)
        }
        try messages.markProcessed(guid: envelope.guid, receivedAt: receivedAt, context: context)
        if case let .snapshotRequest(timestamp) = document {
            return .handOff(.snapshotRequest(timestamp: timestamp))
        }
        let fromPrimary = envelope.sourceDeviceId == Self.primaryDeviceId && localDeviceId != Self.primaryDeviceId
        if case let .snapshotChunk(chunk) = document, fromPrimary {
            return .handOff(.snapshotChunk(chunk))
        }
        return .recordedOnly
    }

    /// The account's primary (phone) device id: the only source of a linked-state chunk.
    static let primaryDeviceId = 1

    /// Hands a committed `handOff` to its handler (none installed: it was only recorded).
    func deliver(_ handOff: HandOff, from envelope: IncomingEnvelope) async {
        switch handOff {
        case let .call(content):
            await callHandler?.receive(IncomingCallSignal(envelope: envelope, content: content))
        case let .snapshotRequest(timestamp):
            await snapshotHandler?.receive(
                IncomingSnapshotRequest(sourceDeviceId: envelope.sourceDeviceId, timestamp: timestamp)
            )
        case let .snapshotChunk(chunk):
            await snapshotChunkHandler?.receive(IncomingSnapshotChunk(chunk: chunk))
        case let .groupDisbandConfirm(groupID):
            await disbandHandler?.disbandReceived(groupID: groupID)
        }
    }
}
