import Foundation
import MsgrCore
import MsgrProtocol
import MsgrStorage

/// Call history's side of the ONE call coordinator (MSGR-8.8-IOS): a third consumer of `CallCoordinator`'s
/// callId-scoped events, beside `CallPresentation` and `CallKitBridge`, that turns them into `call_history` rows (and a
/// missed call's conversation row) in the encrypted store — never a state machine of its own.
///
/// Invariants:
/// - It is registered as an observer when the coordinator is BUILT (`CallCoordinator(observers:)`), so no event —
///   not even one a VoIP-push-built stack handles before any screen exists — reaches the coordinator's other
///   consumers without reaching history.
/// - `.missed` (stale offer, or hung up while it rang) is recorded as missed with the offer's media kind and relay
///   timestamp; `.ended` maps the call's last known state and `CallEndReason` to an outcome (`outcome(for:)`).
///   Dedup and the missed-beats-declined precedence live in `MessageStore.recordCall`, so a replayed callId or the
///   `.ended` that precedes a ringing call's `.missed` can never add a second row.
/// - What it writes is metadata only: callId, peer, direction, media kind, times, outcome. No SDP, ICE or key
///   material ever reaches it (`CallEvent` carries none), and nothing here logs.
/// - A store that cannot be opened or written loses that one record; the call itself is never affected.
actor CallHistoryRecorder {
    /// What the recorder knows of a call from its `.outgoing` / `.incoming` and `.phase` events.
    private struct Tracked {
        let session: CallSession
        let startedAt: Date
        var accepted = false
        var connectedAt: Date?
    }

    private let store: @Sendable () throws -> MessageStore
    private let now: @Sendable () -> Date
    private var calls: [String: Tracked] = [:]
    /// Calls that ended recently, so a `.missed` published right after `.ended` still finds its start time.
    private var ended: [String: Tracked] = [:]
    private var endedOrder: [String] = []
    private var handled = 0
    private var consumer: Task<Void, Never>?

    /// `store` opens the encrypted store on the first write (never at launch); `now` stamps the times (tests pin it).
    init(store: @escaping @Sendable () throws -> MessageStore, now: @escaping @Sendable () -> Date = { Date() }) {
        self.store = store
        self.now = now
    }

    /// A recorder and the observer continuation to hand to `CallCoordinator(observers:)`; the recorder consumes it
    /// from now on.
    static func make(
        store: @escaping @Sendable () throws -> MessageStore,
        now: @escaping @Sendable () -> Date = { Date() }
    ) -> (recorder: CallHistoryRecorder, observer: AsyncStream<CallEvent>.Continuation) {
        let (events, observer) = AsyncStream<CallEvent>.makeStream(bufferingPolicy: .unbounded)
        let recorder = CallHistoryRecorder(store: store, now: now)
        Task { await recorder.consume(events) }
        return (recorder, observer)
    }

    deinit { consumer?.cancel() }

    private func consume(_ events: AsyncStream<CallEvent>) {
        consumer = Task { [weak self] in
            for await event in events {
                await self?.handle(event)
            }
        }
    }

    /// How many coordinator events this recorder has applied (a test waits on it, never on a sleep).
    var eventsHandled: Int {
        handled
    }

    func handle(_ event: CallEvent) {
        handled += 1
        switch event {
        case let .outgoing(session), let .incoming(session):
            calls[session.callId] = Tracked(session: session, startedAt: now())
        case let .phase(callId, phase):
            recordPhase(phase, callId: callId)
        case let .ended(callId, reason):
            recordEnded(callId, reason: reason)
        case let .missed(callId, peerAci, video, offeredAt):
            recordMissed(callId, peerAci: peerAci, video: video, offeredAt: offeredAt)
        case .transport, .muted, .camera, .facing, .ringback:
            break
        }
    }

    /// An incoming call moving to `.connecting` was accepted; `.connected` stamps when media first flowed.
    private func recordPhase(_ phase: CallPhase, callId: String) {
        guard var call = calls[callId] else { return }
        if phase == .connecting, call.session.direction == .incoming {
            call.accepted = true
        }
        if phase == .connected, call.connectedAt == nil {
            call.connectedAt = now()
        }
        calls[callId] = call
    }

    private func recordEnded(_ callId: String, reason: CallEndReason) {
        guard let call = calls.removeValue(forKey: callId) else { return }
        remember(call)
        write(CallHistoryRecord(
            callId: callId,
            peerAci: call.session.peerAci,
            direction: call.session.direction,
            video: call.session.video,
            startedAt: Self.milliseconds(call.startedAt),
            connectedAt: call.connectedAt.map(Self.milliseconds),
            endedAt: Self.milliseconds(now()),
            outcome: Self.outcome(
                for: reason,
                direction: call.session.direction,
                accepted: call.accepted,
                connected: call.connectedAt != nil
            )
        ))
    }

    /// A stale offer is dated by its relay timestamp; one hung up while it rang also by when it ended.
    private func recordMissed(_ callId: String, peerAci: String, video: Bool, offeredAt: Int64?) {
        let known = ended[callId] ?? calls[callId]
        let startedAt = offeredAt ?? known.map { Self.milliseconds($0.startedAt) } ?? Self.milliseconds(now())
        write(CallHistoryRecord(
            callId: callId,
            peerAci: peerAci,
            direction: .incoming,
            video: video,
            startedAt: startedAt,
            endedAt: known == nil ? nil : Self.milliseconds(now()),
            outcome: .missed
        ))
    }

    /// The outcome of a call that ended for `reason`: busy / failed as reported; otherwise completed once it
    /// connected, unanswered for an outgoing call that never did, declined for an incoming one this side ended while
    /// it rang (a caller's hangup while it rang is ALSO `.missed`, which the store lets win), and failed for an
    /// incoming one accepted but never connected.
    static func outcome(
        for reason: CallEndReason,
        direction: CallDirection,
        accepted: Bool,
        connected: Bool
    ) -> CallOutcome {
        switch reason {
        case .busy: return .busy
        case .failed: return .failed
        case .hangup, .timeout:
            if connected {
                return .completed
            }
            if direction == .outgoing {
                return .unanswered
            }
            return accepted ? .failed : .declined
        }
    }

    private func remember(_ call: Tracked) {
        ended[call.session.callId] = call
        endedOrder.append(call.session.callId)
        if endedOrder.count > 16 {
            ended[endedOrder.removeFirst()] = nil
        }
    }

    private func write(_ record: CallHistoryRecord) {
        _ = try? store().recordCall(record)
    }

    private static func milliseconds(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000).rounded())
    }
}
