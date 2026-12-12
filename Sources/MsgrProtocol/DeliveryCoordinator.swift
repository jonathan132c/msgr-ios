import Foundation
import MsgrAPI
import MsgrStorage

/// Live delivery (MSGR-4.7-IOS): owns the websocket and `GET /messages` pull path, feeding ONE `EnvelopeProcessor`.
///
/// Invariants:
/// - Every envelope, from the socket or the pull path, goes through `handle`, which a FIFO gate serialises: exactly one
///   envelope is processed at a time, so a guid delivered by both paths is decrypted once and is `.duplicate` the
///   second time (the actor alone would not do — `process` suspends and the actor is reentrant).
/// - An envelope is acked (socket `{"ack"}` / `DELETE /messages/{guid}`) only after its processing committed: a stored
///   text, a receipt / typing / unsupported / undecryptable row, or a duplicate. Poison the processor throws
///   (`.unsupportedEnvelopeType`, `.invalidEnvelope`) is recorded with `MessageStore.markProcessed` and acked so it
///   cannot block the queue. A transient failure (`.storage`, `.missingCredential`) is never acked: it is redelivered.
/// - Every socket connect runs a drain: `GET /messages` pages, each processed in the relay's (server-timestamp)
///   order and never re-sorted by the sender's `timestamp`, until `more == false` (or an empty page), DELETE after
///   each handled envelope; then `afterDrain` (the shell's prekey rotation, so one `PreKeyManager` runs at a time).
///   A drain already in flight is joined, never doubled.
/// - A drain may carry a time budget (`drain(budget:)`, the push wake's) and `stopDrain()` ends one early. Either way
///   it stops only BETWEEN pages and envelopes — never between an envelope's commit and its DELETE — returns what it
///   stored, and skips `afterDrain`; what it did not delete stays queued for the next drain. The deadline belongs to
///   the drain in flight: a joiner can only bring it closer, and a new drain starts without one.
/// - Profiles (MSGR-2.9-IOS): after storing a text — the only kind that shares a profile key — and after
///   every full drain, `profiles.refreshPending()` runs on a task of its own, OUTSIDE the FIFO gate and after the ack
///   decision, so a profile fetch never delays an ack or the next envelope. A fetch that failed earlier is retried
///   there once its backoff passed, without the peer sharing the key again.
/// - An incoming attachment message asks for its download (`onAttachmentAcked`) only AFTER its envelope was acked:
///   on the socket once its ack frame was sent; on the pull path through `afterDrain`, which runs after the drain's
///   DELETEs. `onNewText` (the notification) never starts one, and a text never asks for one (MSGR-5.5-IOS).
///   MSGR-4.24-IOS: `onNewText` also names a stored Undecryptable / Unsupported / Dropped content row.
/// - MSGR-19.5-IOS: a peer's reaction SET on this account's own message is handed to `onReaction` (its
///   `ReactionNotice`) after the envelope committed and before its ack, like `onNewText`; a removal or a reaction to
///   the peer's own message never is.
/// - Foreground connects; background disconnects after a 10 s grace (cancelled by a return to the foreground). Close
///   code 4409 (signed in elsewhere) is terminal: the coordinator stays disconnected and calls `onReplaced`.
///   MSGR-32.8-IOS: code 4403 (this device was unlinked) is terminal the same way: `onUnlinked` once, then `connect`
///   refuses.
/// - MSGR-4.21-IOS: the app and its Notification Service Extension drain the same mailbox into the same database. With
///   an `envelopeLock` (the App Group's `CrossProcessLock`) every envelope is processed — duplicate check, decrypt,
///   commit — while holding it, so the two processes never decrypt the same envelope; it is released as soon as the
///   transaction committed (`EnvelopeProcessor.process(_:committed:)`), so the delivery receipt's network send and a
///   call hand-off run OUTSIDE it and never keep the other process waiting; a lock not acquired within
///   `lockTimeout` is a transient failure (`.retryLater`, never acked). `deferEnvelope` names envelopes this
///   coordinator must leave to another process (the extension leaves calls and own-device syncs to the app): the
///   drain SKIPS such an envelope, unprocessed and unacked, and continues with the later envelopes; a page with
///   nothing but skipped envelopes ends the paging (the relay would serve it again), and a drain that skipped one
///   skips `afterDrain`, like a spent budget.
/// - Nothing here logs; failures are payload-free.
public actor DeliveryCoordinator {
    /// Builds the socket with the coordinator's event handler; nil runs the pull path only.
    public typealias SocketFactory = @Sendable (
        _ onEvent: @escaping @Sendable (MessageSocketEvent) async -> Void
    ) -> MessageSocket?

    /// How long the socket stays up after the app enters the background.
    public static let backgroundGrace: Duration = .seconds(10)

    let processor: EnvelopeProcessor
    let messages: MessageStore
    let client: MsgrClient
    let clock: PreKeyClock
    private let makeSocket: SocketFactory
    private let sleep: UploadBackoff.Sleeper
    private let beforeDrain: @Sendable () async -> Void
    private let afterDrain: @Sendable () async -> Void
    private let onNewText: @Sendable (String) async -> Void
    private let onReaction: @Sendable (ReactionNotice) async -> Void
    private let onReplaced: @Sendable () async -> Void
    private let onUnlinked: @Sendable () async -> Void
    private let profiles: ProfileRefresher?
    private let onAttachmentAcked: @Sendable () async -> Void
    /// The cross-process lock every envelope is processed under (MSGR-4.21-IOS); nil processes without one.
    let envelopeLock: (any DeliveryLocking)?
    private let lockTimeout: Duration
    let deferEnvelope: @Sendable (IncomingEnvelope) -> Bool
    /// Socket guids whose envelope stored an attachment message, until their ack frame was sent.
    private var attachmentsAwaitingAck: Set<String> = []

    var socket: MessageSocket?
    var connected = false
    /// True once the server closed with 4409.
    public private(set) var isReplaced = false
    /// True once the server closed with 4403: this device was unlinked (MSGR-32.8-IOS).
    public private(set) var isUnlinked = false
    var grace: Task<Bool, Never>?
    var graceGeneration = UUID()
    private var drainInFlight: Task<Result<DrainResult, DeliveryFailure>, Never>?
    /// When the drain in flight must stop; nil runs it to the end. Reset each time a new drain starts.
    private var drainDeadline: Date?

    private var gateBusy = false
    private var gateWaiters: [CheckedContinuation<Void, Never>] = []
    /// MSGR-24.3-IOS: envelopes in flight and whether background protection is ending (`+Suspension`).
    var suspension = SuspensionState()

    public init(
        processor: EnvelopeProcessor,
        messages: MessageStore,
        client: MsgrClient,
        makeSocket: @escaping SocketFactory = { _ in nil },
        sleep: @escaping UploadBackoff.Sleeper = UploadBackoff.taskSleep,
        clock: PreKeyClock = .system,
        beforeDrain: @escaping @Sendable () async -> Void = {},
        afterDrain: @escaping @Sendable () async -> Void = {},
        onNewText: @escaping @Sendable (String) async -> Void = { _ in },
        onReplaced: @escaping @Sendable () async -> Void = {},
        profiles: ProfileRefresher? = nil,
        onAttachmentAcked: @escaping @Sendable () async -> Void = {},
        envelopeLock: (any DeliveryLocking)? = nil,
        lockTimeout: Duration = .seconds(5),
        deferEnvelope: @escaping @Sendable (IncomingEnvelope) -> Bool = { _ in false },
        expirySettleBudget: Duration = DeliveryCoordinator.suspensionExpiryBudget,
        onReaction: @escaping @Sendable (ReactionNotice) async -> Void = { _ in },
        onUnlinked: @escaping @Sendable () async -> Void = {}
    ) {
        self.onUnlinked = onUnlinked
        self.onReaction = onReaction
        self.envelopeLock = envelopeLock
        self.lockTimeout = lockTimeout
        self.deferEnvelope = deferEnvelope
        self.processor = processor
        self.messages = messages
        self.client = client
        self.makeSocket = makeSocket
        self.sleep = sleep
        self.clock = clock
        self.beforeDrain = beforeDrain
        self.afterDrain = afterDrain
        self.onNewText = onNewText
        self.onReplaced = onReplaced
        self.profiles = profiles
        self.onAttachmentAcked = onAttachmentAcked
        suspension.expiryBudget = expirySettleBudget
    }

    // MARK: - Lifecycle

    /// Starts the socket (each of its connects runs a drain). Without a socket it runs one drain. A no-op once
    /// replaced or while connected.
    public func connect() async {
        guard !isReplaced, !isUnlinked, !connected else { return }
        suspension.socketQuiesced = false
        if socket == nil {
            socket = makeSocket { [weak self] event in await self?.socketEvent(event) }
        }
        guard let socket else {
            startDrain()
            return
        }
        connected = true
        await socket.start(
            handler: { [weak self] envelope in
                await self?.socketFrame(envelope) ?? .retryLater
            },
            afterAck: { [weak self] guid in
                await self?.socketAcked(guid)
            }
        )
    }

    /// Stops the socket.
    public func disconnect() async {
        graceGeneration = UUID()
        grace?.cancel()
        grace = nil
        connected = false
        await socket?.stop()
    }

    /// The app became active: cancel a pending background disconnect and connect if not connected.
    public func enterForeground() async {
        suspension.quiesced = false
        suspension.socketQuiesced = false
        graceGeneration = UUID()
        grace?.cancel()
        grace = nil
        if connected {
            await beforeDrain()
        }
        await connect()
    }

    /// Disconnects after the single grace timer; true only AFTER the socket stopped. Cancellation or a newer
    /// foreground returns false, so the background owner never suspends a newer foreground's database users.
    @discardableResult
    public func enterBackground(sleep: UploadBackoff.Sleeper? = nil) async -> Bool {
        guard !Task.isCancelled else { return false }
        grace?.cancel()
        let generation = UUID()
        graceGeneration = generation
        let sleep = sleep ?? self.sleep
        let task = Task { [weak self] in
            do {
                try await sleep(Self.backgroundGrace)
            } catch {
                return false
            }
            return await self?.graceElapsed(generation) ?? false
        }
        grace = task
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func socketEvent(_ event: MessageSocketEvent) async {
        switch event {
        case .connected:
            // A guid whose ack frame never went out is redelivered (a duplicate); this drain's afterDrain covers it.
            attachmentsAwaitingAck.removeAll()
            startDrain()
        case .disconnected:
            break
        case .replaced:
            isReplaced = true
            connected = false
            await onReplaced()
        case .unlinked:
            // MSGR-32.8-IOS: the server deleted this device (close 4403). Terminal like 4409; the owner erases.
            (isUnlinked, connected) = (true, false)
            await onUnlinked()
        }
    }

    private func startDrain() {
        Task { _ = try? await self.drain() }
    }

    // MARK: - Pull path

    /// `GET /messages` → process → `DELETE /messages/{guid}` until `more == false`, each page in server-timestamp
    /// order; then `afterDrain`. A failed request or a transient envelope failure stops it (`DeliveryFailure`); what
    /// was not deleted is fetched again by the next drain. A drain already running is joined.
    ///
    /// With a `budget`, the drain stops once it has run that long (or at the earlier deadline of the drain it joined):
    /// it finishes the envelope in hand, returns the texts stored so far and skips `afterDrain`. nil runs to the end.
    @discardableResult
    public func drain(budget: Duration? = nil) async throws(DeliveryFailure) -> DrainResult {
        let deadline = budget.map { clock.now().addingTimeInterval(Self.timeInterval($0)) }
        let task: Task<Result<DrainResult, DeliveryFailure>, Never>
        if let drainInFlight {
            task = drainInFlight
            if let deadline {
                drainDeadline = min(drainDeadline ?? deadline, deadline)
                suspension.drainWakeProtected = true
            }
        } else {
            suspension.quiesced = false
            suspension.drainWakeProtected = budget != nil
            drainDeadline = deadline
            task = Task { await self.runDrain() }
            drainInFlight = task
        }
        let result = await task.value
        if drainInFlight == task {
            drainInFlight = nil
            suspension.drainWakeProtected = false
        }
        return try result.get()
    }

    /// Ends the drain in flight at its next stop point (as if its budget ran out). A no-op when none is running.
    public func stopDrain() {
        guard drainInFlight != nil else { return }
        drainDeadline = .distantPast
    }

    var isPastDeadline: Bool {
        drainDeadline.map { clock.now() >= $0 } ?? false
    }

    private func runDrain() async -> Result<DrainResult, DeliveryFailure> {
        if drainDeadline == nil {
            await beforeDrain()
        }
        var newTexts: [String] = []
        var deferredAny = false
        var unannounced = false
        func result(completed: Bool) -> Result<DrainResult, DeliveryFailure> {
            .success(DrainResult(newTexts: newTexts, completed: completed, storedUnannounced: unannounced))
        }
        while true {
            // Out of time: return what was stored; skip afterDrain, the next full drain runs it.
            guard !isPastDeadline else { return result(completed: false) }
            let page: IncomingEnvelopeList
            let pass: PagePass
            do {
                page = try await client.fetchMessages()
            } catch {
                return .failure(.network)
            }
            // Expiry may have stopped the drain while GET was in flight. An empty page still must not run
            // afterDrain (prekey rotation and attachment work can access storage after protection has ended).
            guard !isPastDeadline else { return result(completed: false) }
            do {
                pass = try await drainPage(page.messages).get()
            } catch {
                return .failure(error)
            }
            newTexts += pass.newTexts
            deferredAny = deferredAny || pass.deferred
            unannounced = unannounced || pass.storedUnannounced
            guard !pass.outOfTime, !isPastDeadline else { return result(completed: false) }
            // The relay has no cursor: a page whose every envelope was skipped would come back unchanged forever.
            guard page.more, !page.messages.isEmpty, pass.progressed else { break }
        }
        // An envelope was left for another process: the drain is not complete, so it skips afterDrain like a spent
        // budget (the deferring process — the extension — has none; the app, which runs it, never defers).
        guard !deferredAny else { return result(completed: false) }
        await afterDrain()
        refreshProfiles()
        return result(completed: true)
    }

    // MARK: - One envelope

    /// Processes one envelope behind the FIFO gate and says whether it may be acked. The socket's frame handler.
    public func handle(_ envelope: IncomingEnvelope) async -> SocketAckDecision {
        await process(envelope, fromSocket: true).decision
    }

    /// The socket sent `guid`'s ack frame: an attachment message's download may start now.
    private func socketAcked(_ guid: String) async {
        guard attachmentsAwaitingAck.remove(guid) != nil else { return }
        await onAttachmentAcked()
    }

    func processEnvelope(_ envelope: IncomingEnvelope, fromSocket: Bool) async -> Handled {
        await acquireGate()
        // MSGR-4.21-IOS: the other process may be processing this very envelope; wait for it (bounded) so the guid is
        // a duplicate here instead of a second decrypt.
        if let envelopeLock, await !envelopeLock.acquire(timeout: lockTimeout) {
            releaseGate()
            return Handled(decision: .retryLater)
        }
        guard beginHolding(fromSocket: fromSocket) else { return Handled(decision: .retryLater) }
        defer { endHolding() }
        // The lock covers the duplicate check, decrypt and commit only: `apply` releases it once the transaction
        // committed, before the delivery receipt goes over the network. Releasing again here is a no-op after that;
        // it frees the lock after a transaction that threw, or after poison was recorded under it.
        let outcome = await apply(envelope)
        envelopeLock?.release()
        releaseGate()
        if let text = outcome.newText {
            refreshProfiles()
            await onNewText(text)
        } else if let row = outcome.systemRow {
            await onNewText(row)
        } else if let reaction = outcome.reaction {
            await onReaction(reaction)
        }
        return outcome
    }

    /// Starts `profiles.refreshPending()` on its own task (never awaited here, so it cannot hold the gate or an ack).
    private func refreshProfiles() {
        guard let profiles else { return }
        Task { await profiles.refreshPending() }
    }
}

/// Socket lifecycle helpers, bookkeeping, the FIFO gate and the drain's time helper (an envelope's ack decision,
/// `apply`, lives beside `Handled` in DeliveryCoordinator+Drain.swift).
extension DeliveryCoordinator {
    /// The socket's frame handler: `handle`, remembering an attachment message's guid until its ack frame was sent.
    private func socketFrame(_ envelope: IncomingEnvelope) async -> SocketAckDecision {
        let handled = await process(envelope, fromSocket: true)
        if handled.decision == .ack, handled.attachment {
            attachmentsAwaitingAck.insert(envelope.guid)
        }
        return handled.decision
    }

    private func acquireGate() async {
        guard gateBusy else {
            gateBusy = true
            return
        }
        await withCheckedContinuation { gateWaiters.append($0) }
    }

    /// Hands the gate to the longest waiter, or frees it.
    func releaseGate() {
        if gateWaiters.isEmpty {
            gateBusy = false
        } else {
            gateWaiters.removeFirst().resume()
        }
    }

    private static func timeInterval(_ duration: Duration) -> TimeInterval {
        let parts = duration.components
        return TimeInterval(parts.seconds) + TimeInterval(parts.attoseconds) / 1e18
    }
}
