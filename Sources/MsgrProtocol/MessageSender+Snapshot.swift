import Foundation
import LibSignalClient
import MsgrAPI

/// The linked-device initial state's transport (MSGR-7.4-IOS, docs/linked-initial-state.md): each `snapshotChunk` goes
/// to this account's own aci in envelope type `sync`, through the same per-device LibSignalClient sessions as the
/// MSGR-7.3-IOS fan-out.
///
/// Invariants:
/// - ONLY the requesting device's entry carries the chunk. The relay requires an own-aci batch to address every other
///   live device of the account (msgr-server `storeBatch`), so each other device gets the padded `{"v":1}` filler in
///   its place — a document every client reads as nothing (a `sync` carrying no `sentSync` is only recorded).
/// - Sessions come from `ensureSessions`, so a device whose bundle is not under THIS device's identity key (a
///   relay-made ghost) gets no session and nothing is sent (`.invalidBundle`).
/// - A 409 / 410 earns exactly one retry after archiving the extra / stale sessions and re-reading `GET /devices`; a
///   requester no longer on the list (revoked or unlinked meanwhile) gets nothing (`.noDevices`).
/// - Nothing logs; failures are payload-free `MessageSendFailure`s.
extension MessageSender {
    /// What every own device other than the requester receives in a snapshot batch.
    static let snapshotFiller = Data(#"{"v":1}"#.utf8)

    /// Sends `chunk` to own device `requester`, in one `sync` batch over `roster` (the account's device ids as
    /// `GET /devices` answered at response time; this device is left out).
    func sendSnapshotChunk(
        _ chunk: ContentDocument.SnapshotChunk,
        to requester: Int,
        roster: [Int]
    ) async throws(MessageSendFailure) {
        let local = try localAddress()
        let own = local.name
        var targets = Array(Set(roster.filter { $0 != Int(local.deviceId) })).sorted()
        guard targets.contains(requester) else { throw .noDevices }
        let payload = ContentPadding.pad(ContentDocument.snapshotChunk(chunk).encoded())
        let timestamp = nextTimestamp()
        var retried = false
        while true {
            try await ensureSessions(own, devices: targets, local: local)
            let batch = try snapshotBatch(
                payload: payload,
                requester: requester,
                devices: targets,
                timestamp: timestamp,
                local: local
            )
            guard let error = await rejection(of: batch, to: own) else { return }
            guard !retried else { throw Self.finalFailure(error) }
            retried = true
            switch error {
            case let .mismatchedDevices(mismatch):
                for deviceId in mismatch.extraDevices {
                    try archive(own, deviceId: deviceId)
                }
            case let .staleDevices(stale):
                for deviceId in stale.staleDevices {
                    try archive(own, deviceId: deviceId)
                }
            default:
                throw Self.finalFailure(error)
            }
            targets = await otherOwnDevices(forceRefresh: true)
            guard targets.contains(requester) else { throw .noDevices }
        }
    }

    /// The chunk for `requester`, the filler for every other device of `devices`, in device order, all typed `sync`.
    /// Also the shape of a linked device's snapshot request (MessageSender+SnapshotRequest, MSGR-32.13-IOS).
    func snapshotBatch(
        payload: Data,
        requester: Int,
        devices: [Int],
        timestamp: Int64,
        local: ProtocolAddress
    ) throws(MessageSendFailure) -> OutgoingMessageBatch {
        let own = local.name
        let others = devices.filter { $0 != requester }.compactMap { UInt32(exactly: $0) }
        guard let target = UInt32(exactly: requester) else { throw .deviceListRejected }
        var messages = try encrypt(payload, to: own, devices: [target], timestamp: timestamp, local: local).messages
        if !others.isEmpty {
            let filler = ContentPadding.pad(Self.snapshotFiller)
            messages += try encrypt(filler, to: own, devices: others, timestamp: timestamp, local: local).messages
        }
        return OutgoingMessageBatch(
            timestamp: timestamp,
            messages: messages.sorted { $0.destinationDeviceId < $1.destinationDeviceId }.map { message in
                OutgoingMessageBatch.Message(
                    destinationDeviceId: message.destinationDeviceId,
                    destinationRegistrationId: message.destinationRegistrationId,
                    type: EnvelopeProcessor.syncType,
                    content: message.content
                )
            }
        )
    }
}
