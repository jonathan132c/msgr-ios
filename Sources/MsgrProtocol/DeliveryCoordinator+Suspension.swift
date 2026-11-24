import Foundation
import MsgrAPI

/// MSGR-24.3-IOS (`0xdead10cc`): iOS kills an app suspended while it holds a file lock in the App Group container.
/// `MessageSocket.stop()` and `stopDrain()` only stop FURTHER envelopes; the one in hand keeps running — holding the
/// cross-process delivery flock through its duplicate check, decrypt and commit, and (in the app) the notification
/// flock while its banner is decided in `onNewText`. So whatever ends background protection waits for it first:
///
/// - Every envelope is counted in flight from before the FIFO gate until its `onNewText` returned, and counted as
///   holding from the moment it won the delivery lock (and the gate) until then.
/// - The grace's elapse stops the socket and waits for the in-flight count to reach zero, bounded by
///   `suspensionSettleBudget` (background time still remains then). That count includes an envelope of a push wake's
///   drain: waiting for it is bounded and harmless, and it keeps the rule "nothing in hand at suspension" simple.
/// - A task's expiry (`stopBackgroundWork`, `stopDrainForSuspension`) runs inside the expiration handler, when iOS
///   is about to kill a task that is not ended: it waits only for an envelope that HOLDS the lock — one still polling
///   it (`LOCK_NB`) or queued at the gate holds nothing — and at most `suspensionExpiryBudget`, so the wait can never
///   trade a `0xdead10cc` for a watchdog kill.
/// - The refusal has two levels. The grace's elapse ends only the scene's protection: it refuses late SOCKET frames
///   (`socketQuiesced`) — the stopped socket may still deliver one it had read — and stops a drain only when no push
///   wake's budgeted drain owns it (`drainWakeProtected`): a wake's drain holds its own lease, runs on, and is ended
///   by the wake's own `stopDrainForSuspension`. A task's expiry (`stopBackgroundWork`) ends ALL protection: it
///   refuses every envelope (`quiesced`) and stops any drain. A refused envelope is answered `.retryLater` (never
///   acked, redelivered) before touching any lock; one that wins the lock only after the refusal began releases it at
///   once and is refused the same way. The next foreground (or socket connect) admits socket frames again; the next
///   foreground or the next drain lifts the expiry's refusal.
///
/// A suspension's own interruption of a commit is still MSGR-24.1-IOS's (the lock is released on the throw).
extension DeliveryCoordinator {
    /// How long the grace's elapse waits for the envelope in hand: the bounded lock wait plus a commit's headroom.
    public static let suspensionSettleBudget: Duration = .seconds(8)
    /// How long a task's expiry waits for an envelope holding the lock: a commit's headroom, well inside the moment
    /// iOS leaves between the expiration handler and terminating an app that has not ended the task.
    public static let suspensionExpiryBudget: Duration = .seconds(1)

    /// The bookkeeping behind the suspension rule above.
    struct SuspensionState {
        var inFlight = 0
        /// Envelopes that won the delivery lock and the gate and have not finished.
        var holding = 0
        /// True once a task's expiry ended all protection: every new envelope is refused.
        var quiesced = false
        /// True once the scene's grace elapsed: new socket frames are refused; drain pages are not.
        var socketQuiesced = false
        /// True while a push wake's budgeted drain started or joined the drain in flight: the grace leaves it running.
        var drainWakeProtected = false
        var expiryBudget = DeliveryCoordinator.suspensionExpiryBudget
        var idleWaiters: [UUID: IdleWaiter] = [:]
    }

    struct IdleWaiter {
        let holdersOnly: Bool
        let continuation: CheckedContinuation<Void, Never>
    }

    /// Background-task expiry: mark the drain stopped (and refuse new envelopes) before awaiting the socket, without a
    /// network wait; return once no envelope holds the lock (bounded), so the caller may suspend storage and end the
    /// task.
    public func stopBackgroundWork() async {
        beginQuiescing()
        await disconnect()
        await waitForIdle(budget: suspension.expiryBudget, holdersOnly: true)
    }

    /// A push wake's expiry: stop the drain and wait (bounded) for an envelope holding the lock. It refuses nothing,
    /// because the scene's independently protected socket grace may still be running.
    public func stopDrainForSuspension() async {
        stopDrain()
        await waitForIdle(budget: suspension.expiryBudget, holdersOnly: true)
    }

    /// The grace's elapse: refuse new socket frames, stop the scene's own drain (never a push wake's, which holds its
    /// own protection), stop the socket and wait (bounded) for every envelope in flight.
    func graceElapsed(_ generation: UUID) async -> Bool {
        guard graceGeneration == generation, !Task.isCancelled else { return false }
        grace = nil
        connected = false
        suspension.socketQuiesced = true
        if !suspension.drainWakeProtected {
            stopDrain()
        }
        await socket?.stop()
        await waitForIdle()
        return graceGeneration == generation && !Task.isCancelled
    }

    /// Synchronous on purpose: set before any suspension point, so a foreground that interleaves later clears it.
    func beginQuiescing() {
        suspension.quiesced = true
        stopDrain()
    }

    /// Waits until no envelope is in flight (or, `holdersOnly`, none holds the lock), or `budget` elapsed. True when
    /// idle.
    @discardableResult
    func waitForIdle(budget: Duration = suspensionSettleBudget, holdersOnly: Bool = false) async -> Bool {
        guard !isIdle(holdersOnly: holdersOnly) else { return true }
        let id = UUID()
        let timer = Task { [weak self] in
            try? await Task.sleep(for: budget)
            await self?.resumeIdleWaiter(id)
        }
        await withCheckedContinuation {
            suspension.idleWaiters[id] = IdleWaiter(holdersOnly: holdersOnly, continuation: $0)
        }
        timer.cancel()
        return isIdle(holdersOnly: holdersOnly)
    }

    private func isIdle(holdersOnly: Bool) -> Bool {
        (holdersOnly ? suspension.holding : suspension.inFlight) == 0
    }

    private func resumeIdleWaiter(_ id: UUID) {
        suspension.idleWaiters.removeValue(forKey: id)?.continuation.resume()
    }

    private func resumeSettledWaiters() {
        for (id, waiter) in suspension.idleWaiters where isIdle(holdersOnly: waiter.holdersOnly) {
            suspension.idleWaiters.removeValue(forKey: id)
            waiter.continuation.resume()
        }
    }

    /// The envelope won the delivery lock and the gate. False, with both released, when the protection covering its
    /// path ended while it waited (holding nothing): the caller refuses it, so nothing is decrypted into the
    /// suspension.
    func beginHolding(fromSocket: Bool) -> Bool {
        guard !refuses(fromSocket: fromSocket) else {
            envelopeLock?.release()
            releaseGate()
            return false
        }
        suspension.holding += 1
        return true
    }

    /// The envelope's commit and `onNewText` are done.
    func endHolding() {
        suspension.holding -= 1
        resumeSettledWaiters()
    }

    /// Every envelope's entry (socket frame and `handle` with `fromSocket`, drain page without): counted in flight for
    /// the whole of `processEnvelope`, `onNewText` included; refused while the protection covering its path is ending.
    func process(_ envelope: IncomingEnvelope, fromSocket: Bool) async -> Handled {
        guard !refuses(fromSocket: fromSocket) else { return Handled(decision: .retryLater) }
        suspension.inFlight += 1
        defer {
            suspension.inFlight -= 1
            resumeSettledWaiters()
        }
        return await processEnvelope(envelope, fromSocket: fromSocket)
    }

    /// A task's expiry refuses every envelope; the grace's elapse refuses socket frames only.
    private func refuses(fromSocket: Bool) -> Bool {
        suspension.quiesced || (fromSocket && suspension.socketQuiesced)
    }
}
