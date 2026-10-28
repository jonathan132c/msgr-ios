import Foundation
import MsgrAPI
import MsgrStorage

/// The phone's producer of the linked-device initial state (MSGR-7.4-IOS, docs/linked-initial-state.md): answers an
/// own device's `snapshotRequest` (handed over by `EnvelopeProcessor`) with the `msgr-linked-initial-state-v1`
/// document of the production stores, in `snapshotChunk`s sent ONLY to the requesting device.
///
/// Invariants:
/// - Authorization happens in two places, both required. `EnvelopeProcessor` hands over a request only from a `sync`
///   envelope bound to this account's own aci and identity key. Here, at response time: only the primary (device 1)
///   answers, and only a requester that `GET /devices` lists NOW — a revoked or unlinked device, or one the roster
///   cannot be read for, gets nothing.
/// - The state is read in one transaction (`LinkedStateInventoryStore`) and encoded once; each response gets a FRESH
///   `snapshotId`, so a re-request supersedes any partial earlier response instead of mixing with it.
/// - Every chunk leaves only as LibSignalClient ciphertext (`MessageSender.sendSnapshotChunk`); the first failed
///   chunk ends the response (the requester re-requests; a partial response never completes).
/// - Nothing logs; every outcome is payload-free.
public actor LinkedStateSnapshotCoordinator: SnapshotRequestHandling {
    /// Why a request got nothing.
    public enum Refusal: Error, Equatable, Sendable {
        /// This device is not the primary; only device 1 holds the account's state.
        case notPrimary
        /// The requester is not on the account's current device list (revoked, unlinked, or this device itself).
        case requesterNotLinked
        /// `GET /devices` could not be read, so the requester could not be authorized.
        case rosterUnavailable
        /// The encrypted stores could not be read.
        case storage
        /// The document would need more than `SnapshotChunk.maxChunks` chunks.
        case tooLarge
    }

    /// What one request led to.
    public enum Outcome: Equatable, Sendable {
        /// Every chunk of response `snapshotId` was accepted by the relay.
        case sent(snapshotId: String, chunks: Int)
        /// Nothing was sent.
        case refused(Refusal)
        /// A chunk could not be sent; the response is incomplete and the requester must ask again.
        case failed(MessageSendFailure)
    }

    private let sender: MessageSender
    private let inventory: LinkedStateInventoryStore
    private let client: MsgrClient
    private let clock: PreKeyClock
    private let makeSnapshotId: @Sendable () -> String
    private var observer: (@Sendable (Outcome) -> Void)?

    /// `client` must carry this device's credential (the same one `sender` uses).
    public init(
        sender: MessageSender,
        inventory: LinkedStateInventoryStore,
        client: MsgrClient,
        clock: PreKeyClock = .system,
        makeSnapshotId: @escaping @Sendable () -> String = { UUID().uuidString.lowercased() }
    ) {
        self.sender = sender
        self.inventory = inventory
        self.client = client
        self.clock = clock
        self.makeSnapshotId = makeSnapshotId
    }

    /// Test seam: `observer` is told each request's outcome once its response finished. Nil in production.
    public func observeOutcomes(_ observer: (@Sendable (Outcome) -> Void)?) {
        self.observer = observer
    }

    public func receive(_ request: IncomingSnapshotRequest) async {
        let outcome = await respond(to: request)
        observer?(outcome)
    }

    /// Authorizes `request`, then reads, encodes, chunks and sends the state to its device.
    public func respond(to request: IncomingSnapshotRequest) async -> Outcome {
        guard let credential = client.credential, credential.deviceId == 1 else { return .refused(.notPrimary) }
        guard request.sourceDeviceId != credential.deviceId else { return .refused(.requesterNotLinked) }
        let roster: [Int]
        do throws(MsgrAPIError) {
            roster = try await client.listDevices().devices.map(\.deviceId)
        } catch {
            return .refused(.rosterUnavailable)
        }
        guard roster.contains(request.sourceDeviceId) else { return .refused(.requesterNotLinked) }
        let bytes: Data
        do throws(MsgrStorageError) {
            bytes = try LinkedStateSnapshot(inventory.read()).encoded()
        } catch {
            return .refused(.storage)
        }
        let snapshotId = makeSnapshotId()
        let timestamp = Int64(clamping: clock.nowMilliseconds)
        guard let chunks = ContentDocument.snapshotChunks(of: bytes, snapshotId: snapshotId, timestamp: timestamp)
        else { return .refused(.tooLarge) }
        for chunk in chunks {
            do throws(MessageSendFailure) {
                try await sender.sendSnapshotChunk(chunk, to: request.sourceDeviceId, roster: roster)
            } catch {
                return .failed(error)
            }
        }
        return .sent(snapshotId: snapshotId, chunks: chunks.count)
    }
}
