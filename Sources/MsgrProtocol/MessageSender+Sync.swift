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
///   is re-read, and the batch is retried exactly ONCE, like the peer path. A failed read is retried only after
///   `ownDevicesFailureRetryInterval`, and overlapping sends share one read (MSGR-11.37-IOS).
/// - A device without a session gets one from `GET /keys/{own aci}/{id}`, which LibSignalClient verifies like any
///   bundle; this device itself is never addressed (the server would count it as extra). The bundle must carry THIS
///   device's identity key (`establishSessions`): a device under any other key is a relay-made ghost, so the fan-out
///   fails (`.invalidBundle`) without a session, an identity row or a copy for it.
/// - The fan-out never fails the send it follows: the peer already has the message. Its failure is returned to tests,
///   never thrown or logged.
extension MessageSender {
    /// How long a successful `GET /devices` read stands before the next send re-reads it.
    static let ownDevicesRefreshInterval: TimeInterval = 5 * 60
    /// How long a FAILED `GET /devices` read stands before a send tries again (MSGR-11.37-IOS): while the route keeps
    /// failing (offline, 5xx, a server without it) sends reuse the last known list instead of each re-asking.
    static let ownDevicesFailureRetryInterval: TimeInterval = 60

    /// What one fan-out did.
    public enum SyncOutcome: Equatable, Sendable {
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
    /// 409 / 410 retry; false when there is no other device to send to. `envelopeType` types every entry (`sync`);
    /// nil keeps each device's own `prekey` / `ciphertext` type (MSGR-33.4-IOS's `groupDisband` own-device copy).
    func submitSync(
        encoded: Data,
        timestamp: Int64,
        envelopeType: String? = EnvelopeProcessor.syncType
    ) async throws(MessageSendFailure) -> Bool {
        let local = try localAddress()
        let own = local.name
        var targets = await otherOwnDevices(forceRefresh: false)
        guard !targets.isEmpty else { return false }
        let plaintext = ContentPadding.pad(encoded)
        var retried = false
        while true {
            try await ensureSessions(own, devices: targets, local: local)
            let batch = try syncBatch(
                plaintext, devices: targets, timestamp: timestamp, local: local, type: envelopeType
            )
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
            // A 409 missingDevices for our own aci means a device linked since the list was read; a linked device
            // learns it from the refusal itself (MessageSender+LinkedSync.swift), the phone re-reads the list.
            targets = await retryTargets(after: error, current: targets)
            guard !targets.isEmpty else { return false }
        }
    }

    /// This account's other device ids, ascending: the cached `GET /devices` answer while it is fresh, else a new
    /// read. Only the primary may list devices, so a linked device starts from the primary and what the relay's 409
    /// taught it (`linkedInitialTargets`, MSGR-32.4-IOS), never reading the list. A failed read keeps the last
    /// known list (empty when there is none) and is not retried until `ownDevicesFailureRetryInterval` has passed;
    /// overlapping callers share the one read in flight. `forceRefresh` (the 409 / 410 path) bypasses the cache, the
    /// failure backoff and any read in flight, so the retry always sees a list read after the refusal.
    func otherOwnDevices(forceRefresh: Bool) async -> [Int] {
        guard let credential = client.credential else { return [] }
        guard credential.deviceId == EnvelopeProcessor.primaryDeviceId else { return linkedInitialTargets() }
        let own = credential.deviceId
        if forceRefresh {
            return await readOwnDevices(excluding: own)
        }
        let now = clock.now()
        let fresh = Self.isWithin(Self.ownDevicesRefreshInterval, since: ownDevicesCheckedAt, now: now)
        let backingOff = Self.isWithin(Self.ownDevicesFailureRetryInterval, since: ownDevicesRead.failedAt, now: now)
        if fresh || backingOff {
            return ownOtherDevices
        }
        if let inFlight = ownDevicesRead.inFlight {
            ownDevicesRead.joinObserver?()
            return await inFlight.value
        }
        let read = Task { await readOwnDevices(excluding: own) }
        ownDevicesRead.inFlight = read
        let devices = await read.value
        ownDevicesRead.inFlight = nil
        return devices
    }

    /// One `GET /devices` read: on success the list and its time are stored and any failure backoff is cleared; on
    /// failure the last known list is kept and the failure time recorded. Never throws or logs.
    private func readOwnDevices(excluding own: Int) async -> [Int] {
        let started = clock.now()
        do throws(MsgrAPIError) {
            let list = try await client.listDevices()
            ownOtherDevices = list.devices.map(\.deviceId).filter { $0 != own }.sorted()
            ownDevicesCheckedAt = started
            ownDevicesRead.failedAt = nil
        } catch {
            // Keep what we had; ask again once the backoff has passed.
            ownDevicesRead.failedAt = started
        }
        return ownOtherDevices
    }

    /// Whether `date` is set and less than `interval` before `now`.
    private static func isWithin(_ interval: TimeInterval, since date: Date?, now: Date) -> Bool {
        date.map { now.timeIntervalSince($0) < interval } ?? false
    }

    /// Test seam: `observer` runs each time a caller joins the `GET /devices` read in flight.
    func observeOwnDevicesJoins(_ observer: @escaping @Sendable () -> Void) {
        ownDevicesRead.joinObserver = observer
    }

    /// Starts a session with each of `devices` (of `own`) that has no usable one (also MSGR-7.4-IOS's snapshot path).
    func ensureSessions(
        _ own: String,
        devices: [Int],
        local: ProtocolAddress
    ) async throws(MessageSendFailure) {
        let active = try activeDevices(own)
        for deviceId in devices where !active.contains(where: { Int($0) == deviceId }) {
            try await establishSessions(own, deviceId: deviceId, local: local)
        }
    }

    /// The own-aci (`local.name`) batch: the peer path's per-device encryption, every entry typed `type` (nil keeps
    /// its own).
    private func syncBatch(
        _ plaintext: Data,
        devices: [Int],
        timestamp: Int64,
        local: ProtocolAddress,
        type: String?
    ) throws(MessageSendFailure) -> OutgoingMessageBatch {
        let ids = devices.compactMap { UInt32(exactly: $0) }
        let batch = try encrypt(plaintext, to: local.name, devices: ids, timestamp: timestamp, local: local)
        return type.map { batch.retyped($0) } ?? batch
    }
}

/// The own-device list's read bookkeeping, held by `MessageSender` (MSGR-11.37-IOS).
struct OwnDevicesReadState {
    /// When the last `GET /devices` read FAILED (nil after a success): a failing read is retried only after
    /// `ownDevicesFailureRetryInterval`, never on every send.
    var failedAt: Date?
    /// The read in flight, which overlapping sends await instead of each starting their own.
    var inFlight: Task<[Int], Never>?
    /// Test seam: told each time a caller joins `inFlight` rather than starting a read. Nil in production.
    var joinObserver: (@Sendable () -> Void)?
}
