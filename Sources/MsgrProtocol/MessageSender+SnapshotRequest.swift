import Foundation
import MsgrAPI

/// A linked device's request for the initial state (MSGR-32.13-IOS, docs/linked-initial-state.md "Consumer"): the
/// padded `snapshotRequest` goes to the account's own aci in ONE `sync` batch, through the same per-device
/// LibSignalClient sessions and the same batch shape as the phone's chunk answer (`snapshotBatch`).
///
/// Invariants:
/// - Only a linked device asks: on the primary (device id 1) nothing is sent (`.noDevices`).
/// - The request is addressed to device 1 alone; every OTHER own device the relay names gets the padded `{"v":1}`
///   filler (the relay requires an own-aci batch to address every live device). A linked device may not read
///   `GET /devices` (primary only), so the other devices are learned from the ONE 409 the relay answers a batch with
///   (`missingDevices` are added, `extraDevices` dropped and their sessions archived), exactly like the chunk path's
///   single retry.
/// - Sessions come from `ensureSessions`, so a device whose bundle is not under THIS account's identity key gets no
///   session and nothing is sent (`.invalidBundle`). A 410 archives the stale sessions and retries once.
/// - A device 1 the relay no longer lists (the phone unlinked or replaced) ends with `.noDevices`.
/// - Nothing logs; failures are payload-free `MessageSendFailure`s.
public extension MessageSender {
    /// Sends the snapshot request stamped `timestamp` to device 1 of this account.
    func sendSnapshotRequest(timestamp: Int64) async throws(MessageSendFailure) {
        let local = try localAddress()
        let primary = EnvelopeProcessor.primaryDeviceId
        guard Int(local.deviceId) != primary else { throw .noDevices }
        let own = local.name
        let payload = ContentPadding.pad(ContentDocument.snapshotRequest(timestamp: timestamp).encoded())
        let sendTimestamp = nextTimestamp()
        var targets = [primary]
        var retried = false
        while true {
            try await ensureSessions(own, devices: targets, local: local)
            let batch = try snapshotBatch(
                payload: payload,
                requester: primary,
                devices: targets,
                timestamp: sendTimestamp,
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
                targets = Set(targets).subtracting(mismatch.extraDevices).union(mismatch.missingDevices)
                    .subtracting([Int(local.deviceId)]).sorted()
            case let .staleDevices(stale):
                for deviceId in stale.staleDevices {
                    try archive(own, deviceId: deviceId)
                }
            default:
                throw Self.finalFailure(error)
            }
            guard targets.contains(primary) else { throw .noDevices }
        }
    }
}
