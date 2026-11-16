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
/// - The response never runs inside the delivery FIFO gate: `receive` only starts it on its own task and returns, so
///   the request is acked and every other envelope (texts, receipts, call offers) keeps flowing while up to
///   `SnapshotChunk.maxChunks` sends are in flight. Nor does the response block this actor: its synchronous read,
///   encode and chunking run off it (`prepareResponse`, nonisolated), so a concurrent `receive` made inside the
///   delivery gate is never held behind them. At most ONE response per requesting device is in flight; a
///   request from a device whose response is still running is dropped (`Refusal.alreadyResponding`) — the running
///   response is the answer, and if it fails the requester asks again.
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
        /// A response to the same device is still in flight; this request was dropped, not answered twice.
        case alreadyResponding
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
    /// The running response per requesting device id (one at most each).
    private var inFlight: [Int: Task<Void, Never>] = [:]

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

    /// Starts the response to `request` on its own task and returns at once (the caller holds the delivery gate), or
    /// drops it when a response to the same device is still in flight.
    public func receive(_ request: IncomingSnapshotRequest) async {
        let device = request.sourceDeviceId
        guard inFlight[device] == nil else {
            observer?(.refused(.alreadyResponding))
            return
        }
        // Registered before this actor can run anything else, so the task's own removal always follows it.
        inFlight[device] = Task { await self.run(request) }
    }

    /// Test seam: returns once no response is in flight (each response's own task finished). Production never waits.
    public func waitUntilIdle() async {
        while let running = inFlight.values.first {
            await running.value
        }
    }

    private func run(_ request: IncomingSnapshotRequest) async {
        let outcome = await respond(to: request)
        inFlight[request.sourceDeviceId] = nil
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
        let prepared: PreparedResponse
        switch await prepareResponse() {
        case let .success(response): prepared = response
        case let .failure(refusal): return .refused(refusal)
        }
        let chunks = prepared.chunks
        for chunk in chunks {
            do throws(MessageSendFailure) {
                try await sender.sendSnapshotChunk(chunk, to: request.sourceDeviceId, roster: roster)
            } catch {
                return .failed(error)
            }
        }
        return .sent(snapshotId: prepared.snapshotId, chunks: chunks.count)
    }

    /// One response's chunks and the fresh `snapshotId` they carry.
    private struct PreparedResponse: Sendable {
        let snapshotId: String
        let chunks: [ContentDocument.SnapshotChunk]
    }

    /// The response's synchronous work — the one-transaction read, the encode, a FRESH `snapshotId`, the timestamp and
    /// the chunking — as one `nonisolated async` step, so it runs on the global concurrent executor (SE-0338), never on
    /// this actor: a `receive` the delivery gate makes meanwhile is not blocked behind it. Touches only immutable
    /// Sendable state.
    private nonisolated func prepareResponse() async -> Result<PreparedResponse, Refusal> {
        let bytes: Data
        do throws(MsgrStorageError) {
            bytes = try LinkedStateSnapshot(inventory.read()).encoded()
        } catch {
            return .failure(.storage)
        }
        let snapshotId = makeSnapshotId()
        let timestamp = Int64(clamping: clock.nowMilliseconds)
        guard let chunks = ContentDocument.snapshotChunks(of: bytes, snapshotId: snapshotId, timestamp: timestamp)
        else { return .failure(.tooLarge) }
        return .success(PreparedResponse(snapshotId: snapshotId, chunks: chunks))
    }
}
