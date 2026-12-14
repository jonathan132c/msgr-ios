import Foundation
import MsgrAPI

/// The linked device's half of the own-device fan-out (MSGR-32.4-IOS, docs/linked-account-state.md "Consumer and
/// producer"): a linked iPad (device id >= 2) produces the same `sync` copies the phone does — sent messages,
/// reactions, edits, pins, timers, read / block state and the store-queued deletions, folders, privacy and nicknames.
///
/// Invariants:
/// - A linked device never calls `GET /devices` (the route is primary-only, MSGR-32.13-IOS). Its first targets are the
///   cached learned list, else the PRIMARY (device 1) alone.
/// - The other devices are learned from the ONE 409 the relay answers an own-aci batch with that misses a live device:
///   `missingDevices` are added, `extraDevices` dropped (their sessions are archived by the caller), this device
///   itself removed — exactly `sendSnapshotRequest`'s rule. A 410 keeps the targets (the stale sessions are archived,
///   the retry re-establishes them). The learned list is kept in `ownOtherDevices` for later sends.
/// - The retry still happens exactly once, in `submitSync`; nothing here logs.
extension MessageSender {
    /// A linked device's first targets: what an earlier send learned, else the primary device.
    func linkedInitialTargets() -> [Int] {
        ownOtherDevices.isEmpty ? [EnvelopeProcessor.primaryDeviceId] : ownOtherDevices
    }

    /// The targets for `submitSync`'s single retry after the relay refused the own-aci batch with `error`.
    /// A linked device derives them from the refusal and remembers them; the phone re-reads `GET /devices`.
    func retryTargets(after error: MsgrAPIError, current: [Int]) async -> [Int] {
        guard let credential = client.credential, credential.deviceId != EnvelopeProcessor.primaryDeviceId else {
            return await otherOwnDevices(forceRefresh: true)
        }
        guard case let .mismatchedDevices(mismatch) = error else { return current }
        let learned = Set(current).subtracting(mismatch.extraDevices).union(mismatch.missingDevices)
            .subtracting([credential.deviceId]).sorted()
        ownOtherDevices = learned
        return learned
    }
}
