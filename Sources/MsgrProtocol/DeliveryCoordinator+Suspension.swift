import Foundation
import MsgrAPI

/// MSGR-24.3-IOS (`0xdead10cc`): iOS kills an app suspended while it holds a file lock in the App Group container.
/// `MessageSocket.stop()` and `stopDrain()` only stop FURTHER envelopes; the one in hand keeps running — holding the
/// cross-process delivery flock through its duplicate check, decrypt and commit, and (in the app) the notification
/// flock while its banner is decided in `onNewText`. So whatever ends background protection waits for it first:
///
/// - Every envelope is counted in flight from before the FIFO gate until its `onNewText` returned.
/// - Ending protection (`stopBackgroundWork`, the grace's elapse, `stopDrainForSuspension`) stops the drain and waits
///   for the count to reach zero, bounded by `suspensionSettleBudget` so a wedged other process cannot hold the
///   background task past what iOS allows (trading a `0xdead10cc` for a watchdog kill).
/// - Once the scene's protection is ending the socket is stopped, yet a frame it had already read may still arrive:
///   it is refused (`.retryLater`, never acked, redelivered) before touching any lock. The next foreground or the
///   next drain (a push wake's, which holds its own protection) admits envelopes again.
///
/// A suspension's own interruption of a commit is still MSGR-24.1-IOS's (the lock is released on the throw).
extension DeliveryCoordinator {
    /// How long ending protection waits for the envelope in hand: the bounded lock wait plus a commit's headroom.
    public static let suspensionSettleBudget: Duration = .seconds(8)

    /// The bookkeeping behind the suspension rule above.
    struct SuspensionState {
        var inFlight = 0
        /// True once the scene's protection is ending: new envelopes are refused.
        var quiesced = false
        var idleWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    }

    /// Background-task expiry: mark the drain stopped (and refuse new envelopes) before awaiting the socket, without a
    /// network wait; return only once no envelope holds a lock, so the caller may suspend storage and end the task.
    public func stopBackgroundWork() async {
        beginQuiescing()
        await disconnect()
        await waitForIdle()
    }

    /// A push wake's expiry: stop the drain and wait for the envelope in hand. It refuses nothing, because the scene's
    /// independently protected socket grace may still be running.
    public func stopDrainForSuspension() async {
        stopDrain()
        await waitForIdle()
    }

    /// Synchronous on purpose: set before any suspension point, so a foreground that interleaves later clears it.
    func beginQuiescing() {
        suspension.quiesced = true
        stopDrain()
    }

    /// Waits until no envelope is in flight, or `budget` elapsed. True when idle.
    @discardableResult
    func waitForIdle(budget: Duration = suspensionSettleBudget) async -> Bool {
        guard suspension.inFlight > 0 else { return true }
        let id = UUID()
        let timer = Task { [weak self] in
            try? await Task.sleep(for: budget)
            await self?.resumeIdleWaiter(id)
        }
        await withCheckedContinuation { suspension.idleWaiters[id] = $0 }
        timer.cancel()
        return suspension.inFlight == 0
    }

    private func resumeIdleWaiter(_ id: UUID) {
        suspension.idleWaiters.removeValue(forKey: id)?.resume()
    }

    /// Every envelope's entry (socket frame, `handle`, drain page): counted in flight for the whole of
    /// `processEnvelope`, `onNewText` included; refused while the scene's protection is ending.
    func process(_ envelope: IncomingEnvelope) async -> Handled {
        guard !suspension.quiesced else { return Handled(decision: .retryLater) }
        suspension.inFlight += 1
        defer {
            suspension.inFlight -= 1
            if suspension.inFlight == 0 {
                let waiters = suspension.idleWaiters.values
                suspension.idleWaiters.removeAll()
                for waiter in waiters {
                    waiter.resume()
                }
            }
        }
        return await processEnvelope(envelope)
    }
}
