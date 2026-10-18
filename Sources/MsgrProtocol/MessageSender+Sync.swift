import Foundation
import LibSignalClient
import MsgrAPI
import MsgrCore

/// Own-device fan-out (MSGR-7.3-IOS): once the account has more than one device, every text this device sends is also
/// encrypted to the account's OTHER devices as a `sentSync` document (docs/content-schema.md), in envelope type `sync`,
/// with one `PUT /messages/{own aci}` after the peer's batch — so a linked desktop or tablet shows what the phone sent.
///
/// Invariants:
/// - The other devices come from `GET /devices` (primary only), read at most every `ownDevicesRefreshInterval` and
///   again whenever the server refuses the own-aci batch (409 / 410): extra and stale sessions are archived, the list
/// is
///   re-read, and the batch is retried exactly ONCE, like the peer path.
/// - A device without a session gets one from `GET /keys/{own aci}/{id}`, which LibSignalClient verifies like any
///   bundle; this device itself is never addressed (the server would count it as extra). The bundle must carry THIS
///   device's identity key (`establishSessions`): a device under any other key is a relay-made ghost, so the fan-out
///   fails (`.invalidBundle`) without a session, an identity row or a copy for it.
/// - The fan-out never fails the send it follows: the peer already has the message. Its failure is returned to tests,
///   never thrown or logged.
extension MessageSender {
    /// How long a successful `GET /devices` read stands before the next send re-reads it.
    static let ownDevicesRefreshInterval: TimeInterval = 5 * 60

    /// What one fan-out did.
    enum SyncOutcome: Equatable, Sendable {
        /// The account has no other device (or its device list could not be read): nothing was sent.
        case notNeeded
        /// The other devices' batch was accepted.
        case sent
        /// The batch was refused or could not be built; the send it followed still stands.
        case failed(MessageSendFailure)
    }

    /// Sends this account's other devices their copy of `document`, which went to `destinationAci` at `timestamp`.
    @discardableResult
    func syncSent(_ document: ContentDocument, to destinationAci: String, timestamp: Int64) async -> SyncOutcome {
        let sync = ContentDocument.sentSync(destinationAci: destinationAci, timestamp: timestamp, content: document)
        do throws(MessageSendFailure) {
            return try await submitSync(encoded: sync.encoded(), timestamp: timestamp) ? .sent : .notNeeded
        } catch {
            return .failed(error)
        }
    }

    /// Encrypts `encoded` for every other device of this account and submits it as one `sync` batch, with the single
    /// 409 / 410 retry; false when there is no other device to send to.
    func submitSync(encoded: Data, timestamp: Int64) async throws(MessageSendFailure) -> Bool {
        let local = try localAddress()
        let own = local.name
        var targets = await otherOwnDevices(forceRefresh: false)
        guard !targets.isEmpty else { return false }
        let plaintext = ContentPadding.pad(encoded)
        var retried = false
        while true {
            try await ensureSessions(own, devices: targets, local: local)
            let batch = try syncBatch(plaintext, to: own, devices: targets, timestamp: timestamp, local: local)
            guard let error = await rejection(of: batch, to: own) else { return true }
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
            // A 409 missingDevices for our own aci means a device linked since the list was read.
            targets = await otherOwnDevices(forceRefresh: true)
            guard !targets.isEmpty else { return false }
        }
    }

    /// This account's other device ids, ascending: the cached `GET /devices` answer while it is fresh, else a new
    /// read. Only the primary may list devices, so any other device has none to sync to. A failed read keeps the last
    /// known list (empty when there is none) and is retried on the next send.
    func otherOwnDevices(forceRefresh: Bool) async -> [Int] {
        guard let credential = client.credential, credential.deviceId == 1 else { return [] }
        let now = clock.now()
        let fresh = ownDevicesCheckedAt.map { now.timeIntervalSince($0) < Self.ownDevicesRefreshInterval } ?? false
        if !forceRefresh, fresh {
            return ownOtherDevices
        }
        do throws(MsgrAPIError) {
            let list = try await client.listDevices()
            ownOtherDevices = list.devices.map(\.deviceId).filter { $0 != credential.deviceId }.sorted()
            ownDevicesCheckedAt = now
        } catch {
            // Keep what we had; the next send asks again.
        }
        return ownOtherDevices
    }

    /// Starts a session with each of `devices` (of `own`) that has no usable one.
    private func ensureSessions(
        _ own: String,
        devices: [Int],
        local: ProtocolAddress
    ) async throws(MessageSendFailure) {
        let active = try activeDevices(own)
        for deviceId in devices where !active.contains(where: { Int($0) == deviceId }) {
            try await establishSessions(own, deviceId: deviceId, local: local)
        }
    }

    /// The own-aci batch: the peer path's per-device encryption, every entry typed `sync`.
    private func syncBatch(
        _ plaintext: Data,
        to own: String,
        devices: [Int],
        timestamp: Int64,
        local: ProtocolAddress
    ) throws(MessageSendFailure) -> OutgoingMessageBatch {
        let ids = devices.compactMap { UInt32(exactly: $0) }
        let batch = try encrypt(plaintext, to: own, devices: ids, timestamp: timestamp, local: local)
        return OutgoingMessageBatch(
            timestamp: batch.timestamp,
            messages: batch.messages.map { message in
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
