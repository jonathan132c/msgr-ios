import Foundation
import MsgrCore
import MsgrProtocol

/// The system call UI's side of the ONE call coordinator (MSGR-8.5-IOS): CallKit ringing and PushKit wake as a second
/// consumer of `CallCoordinator`'s callId-scoped events, beside `CallPresentation` — never a state machine of its own.
/// Plain Swift over the `CallSystemReporting` seam, so all of it runs under `swift test` on macOS; the CallKit /
/// PushKit adapters (`CallKitAdapters.swift`, iOS only) only translate.
///
/// Invariants:
/// - A content-free VoIP push is reported to the system AT ONCE as a placeholder named `placeholderName` (the push
///   carries nothing, so nothing identifying can be shown), and only then pulled through `pull` — the authenticated
///   MSGR-4.7-IOS path (`DeliveryModel.handlePush` → `GET /messages` → `EnvelopeProcessor` → the coordinator).
/// - The decrypted offer is reconciled to that placeholder: one call, its name from `describePeer` (the local
///   conversation title, "Unknown" without one). A repeated push while a placeholder or a call is up reports the SAME
///   UUID again (CallKit refuses a duplicate, so PushKit's report-every-push rule holds and no second call appears).
/// - The placeholder ends when the pull produced no ringing offer: `.unanswered` when it produced a missed (stale)
///   call — the coordinator's own one `.missed`, never a second one from here — `.failed` otherwise (pull failure, an
///   undecryptable or absent offer).
/// - An offer that arrives WITHOUT a placeholder (the socket, a foreground drain) is reported only if it rings
///   (`.incoming`): a stale one is `.missed` only, so it is never reported at all.
/// - Every system action targets only the callId its UUID maps to; an unknown UUID fails without touching the
///   coordinator. `providerDidReset` forgets every call and hangs up the active one once.
/// - Call audio runs only between the system's `didActivate` and `didDeactivate`, and is stopped on every end path.
@MainActor
final class CallKitBridge: CallSystemActionHandling {
    let coordinator: CallCoordinator
    private let reporter: any CallSystemReporting
    private let describePeer: @Sendable (_ aci: String) -> CallPresentation.Peer
    private let pull: @MainActor () async throws -> Void
    private let audio: @Sendable () -> (any CallAudioSessionControlling)?
    private let makeUUID: () -> UUID
    private let lifecycle: BackgroundDatabaseLifecycle?

    /// A reported push whose offer is not known yet. `answered` / `declined` record a user action taken before it was.
    private struct Placeholder {
        let uuid: UUID
        var answered = false
        var declined = false
    }

    private var placeholder: Placeholder?
    private var callIds: [UUID: String] = [:]
    private var uuids: [String: UUID] = [:]
    private var updates: [UUID: CallSystemUpdate] = [:]
    private var directions: [String: CallDirection] = [:]
    /// Every callId this bridge has mapped, so a later `.missed` for it never ends an unrelated placeholder.
    private var seen: Set<String> = []
    private var systemMuted: [String: Bool] = [:]
    private var coordinatorMuted: [String: Bool] = [:]
    private var subscription: Task<Void, Never>?
    private var work: [UUID: Task<Void, Never>] = [:]

    /// `pull`: the push's authenticated pull; `audio`: the media audio switch, or nil; `makeUUID`: test-pinned UUIDs.
    init(
        coordinator: CallCoordinator,
        reporter: any CallSystemReporting,
        describePeer: @escaping @Sendable (String) -> CallPresentation.Peer,
        pull: @escaping @MainActor () async throws -> Void,
        audio: @escaping @Sendable () -> (any CallAudioSessionControlling)? = { nil },
        makeUUID: @escaping () -> UUID = { UUID() },
        lifecycle: BackgroundDatabaseLifecycle? = nil
    ) {
        self.coordinator = coordinator
        self.reporter = reporter
        self.describePeer = describePeer
        self.pull = pull
        self.audio = audio
        self.makeUUID = makeUUID
        self.lifecycle = lifecycle
    }

    deinit { subscription?.cancel() }

    /// Subscribes to the coordinator's events (once).
    func start() async {
        guard subscription == nil else { return }
        subscription = Task {}
        let events = await coordinator.events()
        subscription = Task { [weak self] in
            for await event in events {
                self?.handle(event)
            }
        }
    }

    /// Waits for every coordinator call and pull this bridge started so far (tests; never a fixed sleep).
    func settle() async {
        while let (id, task) = work.first {
            await task.value
            work[id] = nil
        }
    }

    // MARK: - PushKit

    @discardableResult
    func receiveVoIPPush() -> UUID {
        audio()?.useSystemActivation()
        if let pending = placeholder {
            // Its pull is still running: report the same call again (no second call), pull nothing more.
            reporter.reportIncoming(pending.uuid, update: updates[pending.uuid] ?? Self.placeholderUpdate)
            return pending.uuid
        }
        if let known = callIds.keys.first {
            // A call is up: the same UUID again, and a pull in case this push is another caller's offer (the
            // coordinator answers that one `busy`).
            reporter.reportIncoming(known, update: updates[known] ?? Self.placeholderUpdate)
            run { [pull] in try? await pull() }
            return known
        }
        let uuid = makeUUID()
        placeholder = Placeholder(uuid: uuid)
        updates[uuid] = Self.placeholderUpdate
        reporter.reportIncoming(uuid, update: Self.placeholderUpdate)
        run { [weak self] in await self?.pullForPlaceholder(uuid) }
        return uuid
    }

    private static let placeholderUpdate = CallSystemUpdate(displayName: placeholderName, hasVideo: false)

    private func pullForPlaceholder(_ uuid: UUID) async {
        await start()
        let missedBefore = await coordinator.missedCallIds()
        var failed = false
        do {
            try await pull()
        } catch {
            failed = true
        }
        await settlePlaceholder(uuid, missedBefore: missedBefore, pullFailed: failed)
    }

    /// The pull finished: the events it caused may still be buffered, so ask the coordinator what it holds.
    private func settlePlaceholder(_ uuid: UUID, missedBefore: Set<String>, pullFailed: Bool) async {
        guard placeholder?.uuid == uuid else { return }
        let session = await coordinator.activeSession
        if let session, session.direction == .incoming, uuids[session.callId] == nil, placeholder?.uuid == uuid {
            reconcile(session)
            return
        }
        let missedNow = await coordinator.missedCallIds()
        guard placeholder?.uuid == uuid else { return }
        let newlyMissed = missedNow.subtracting(missedBefore)
        // Accounted for here: their still-buffered `.missed` events must not end a later push's placeholder.
        seen.formUnion(newlyMissed)
        endPlaceholder(!pullFailed && !newlyMissed.isEmpty ? .unanswered : .failed)
    }

    /// The placeholder becomes `session`'s call: one call, now named from local data only.
    private func reconcile(_ session: CallSession) {
        guard let pending = placeholder else { return }
        placeholder = nil
        map(pending.uuid, to: session)
        if pending.declined {
            // Declined before its offer arrived: the system already removed it; decline the call to the peer.
            unmap(session.callId)
            runAction { [coordinator] in await coordinator.hangup(callId: session.callId) }
            return
        }
        let update = update(for: session)
        updates[pending.uuid] = update
        reporter.reportUpdate(pending.uuid, update: update)
        if pending.answered {
            runAction { [coordinator] in await coordinator.accept(callId: session.callId) }
        }
    }

    private func endPlaceholder(_ reason: CallSystemEndReason) {
        guard let pending = placeholder else { return }
        placeholder = nil
        updates[pending.uuid] = nil
        if !pending.declined {
            reporter.reportEnded(pending.uuid, reason: reason)
        }
        stopAudioIfIdle()
    }

    // MARK: - Coordinator events

    /// How many coordinator events this bridge has applied (a test waits on it, never on a sleep).
    private(set) var eventsHandled = 0

    func handle(_ event: CallEvent) {
        eventsHandled += 1
        switch event {
        case let .incoming(session):
            incoming(session)
        case let .outgoing(session):
            outgoing(session)
        case let .phase(callId, phase):
            connected(phase, callId: callId)
        case let .muted(callId, muted):
            mutedByCoordinator(muted, callId: callId)
        case let .ended(callId, reason):
            ended(callId, reason: reason)
        case let .missed(callId, _, _, _):
            // Only a push's placeholder is ended for a missed call; an offer that never rang was never reported.
            guard !seen.contains(callId), placeholder != nil else { return }
            seen.insert(callId)
            endPlaceholder(.unanswered)
        case .transport, .camera, .facing, .ringback:
            break
        }
    }

    /// A ringing offer: the push's placeholder if one is waiting, otherwise a new report (socket / foreground path).
    private func incoming(_ session: CallSession) {
        guard uuids[session.callId] == nil else { return }
        if placeholder != nil {
            reconcile(session)
            return
        }
        let uuid = makeUUID()
        map(uuid, to: session)
        let update = update(for: session)
        updates[uuid] = update
        audio()?.useSystemActivation()
        reporter.reportIncoming(uuid, update: update)
    }

    /// This device placed a call: the system starts it (a `CXStartCallAction`), so CallKit owns its audio session.
    private func outgoing(_ session: CallSession) {
        guard uuids[session.callId] == nil else { return }
        let uuid = makeUUID()
        map(uuid, to: session)
        audio()?.useSystemActivation()
        audio()?.prepareCallAudio(video: session.video) // MSGR-8.11-IOS: a call session before CallKit activates it
        reporter.requestStart(uuid, update: update(for: session))
    }

    private func connected(_ phase: CallPhase, callId: String) {
        guard phase == .connected, directions[callId] == .outgoing, let uuid = uuids[callId] else { return }
        reporter.reportConnected(uuid)
    }

    /// The coordinator ended a call the system still shows (the peer, a failure, an in-app End without CallKit).
    private func ended(_ callId: String, reason: CallEndReason) {
        guard let uuid = uuids[callId] else { return }
        unmap(callId)
        reporter.reportEnded(uuid, reason: Self.systemReason(reason))
        stopAudioIfIdle()
    }

    /// The in-app screen (un)muted: mirror it into the system UI unless the system already shows it.
    private func mutedByCoordinator(_ muted: Bool, callId: String) {
        coordinatorMuted[callId] = muted
        guard let uuid = uuids[callId], systemMuted[callId, default: false] != muted else { return }
        systemMuted[callId] = muted
        reporter.requestMuted(muted, uuid: uuid)
    }
}

extension CallKitBridge {
    // MARK: - In-app actions

    /// The call screen's Accept for `callId`: routed through the system (so CallKit activates the audio session) when
    /// the system shows that call; false when it does not, and the caller accepts directly.
    func requestAnswer(callId: String) -> Bool {
        guard let uuid = uuids[callId] else { return false }
        reporter.requestAnswer(uuid)
        return true
    }

    /// The call screen's End for `callId`, routed like `requestAnswer`.
    func requestEnd(callId: String) -> Bool {
        guard let uuid = uuids[callId] else { return false }
        reporter.requestEnd(uuid)
        return true
    }

    // MARK: - System actions

    func perform(_ action: CallSystemAction) -> Bool {
        switch action {
        case let .start(uuid):
            // Only calls this device placed (`.outgoing`) are started; the system cannot place one on its own.
            return callIds[uuid] != nil
        case let .answer(uuid):
            guard callIds[uuid] != nil || placeholder?.uuid == uuid else { return false }
            audio()?.prepareForAnswer(video: updates[uuid]?.hasVideo ?? false) // MSGR-8.12-IOS
            if let callId = callIds[uuid] {
                return runAction { [coordinator] in await coordinator.accept(callId: callId) }
            }
            placeholder?.answered = true
            return true
        case let .end(uuid):
            return end(uuid)
        case let .setMuted(uuid, muted):
            guard let callId = callIds[uuid] else { return false }
            systemMuted[callId] = muted
            if coordinatorMuted[callId, default: false] != muted {
                return runAction { [coordinator] in await coordinator.setMuted(muted, callId: callId) }
            }
            return true
        }
    }

    /// End / Decline from the system UI: the coordinator hangs up (the peer is told), and the call leaves the map at
    /// once, so its `.ended` is not reported back to the system that ended it.
    private func end(_ uuid: UUID) -> Bool {
        if let callId = callIds[uuid] {
            guard runAction({ [coordinator] in await coordinator.hangup(callId: callId) }) else { return false }
            unmap(callId)
            audio()?.stopCallAudio()
            return true
        }
        guard placeholder?.uuid == uuid else { return false }
        placeholder?.declined = true
        stopAudioIfIdle()
        return true
    }

    func providerDidReset() {
        let active = Array(uuids.keys)
        for callId in active {
            unmap(callId)
            runAction { [coordinator] in await coordinator.hangup(callId: callId) }
        }
        placeholder?.declined = true
        audio()?.stopCallAudio()
    }

    func systemAudioActivated() {
        audio()?.systemActivated()
    }

    func systemAudioDeactivated() {
        audio()?.systemDeactivated()
    }

    func systemRefused(_ uuid: UUID) {
        if placeholder?.uuid == uuid {
            placeholder = nil
        } else if let callId = callIds[uuid] {
            unmap(callId)
        }
        updates[uuid] = nil
        stopAudioIfIdle()
    }

    // MARK: - Bookkeeping

    private func map(_ uuid: UUID, to session: CallSession) {
        callIds[uuid] = session.callId
        uuids[session.callId] = uuid
        directions[session.callId] = session.direction
        seen.insert(session.callId)
    }

    private func unmap(_ callId: String) {
        guard let uuid = uuids.removeValue(forKey: callId) else { return }
        callIds[uuid] = nil
        updates[uuid] = nil
        directions[callId] = nil
        systemMuted[callId] = nil
        coordinatorMuted[callId] = nil
    }

    private func stopAudioIfIdle() {
        guard callIds.isEmpty, placeholder == nil else { return }
        audio()?.stopCallAudio()
    }

    private func update(for session: CallSession) -> CallSystemUpdate {
        CallSystemUpdate(displayName: describePeer(session.peerAci).name, hasVideo: session.video)
    }

    /// Starts `operation`, kept until it finishes so `settle()` can wait for it.
    private func run(_ operation: @escaping @MainActor () async -> Void) {
        let id = UUID()
        work[id] = Task { [weak self] in
            await operation()
            self?.work[id] = nil
        }
    }

    /// A ringing call outlives the VoIP pull's lease. Each later system action resumes before touching its Signal
    /// stores and holds its own protection through the operation, sharing scene/push expiry and foreground rules.
    @discardableResult
    private func runAction(_ operation: @escaping @MainActor () async -> Void) -> Bool {
        guard let lifecycle else {
            run(operation)
            return true
        }
        let id = UUID()
        guard let lease = lifecycle.beginWake(name: "msgr.call.action", stop: { [weak self] in
            self?.work[id]?.cancel()
        }) else { return false }
        work[id] = Task { [weak self] in
            defer {
                lifecycle.finish(lease)
                self?.work[id] = nil
            }
            guard !Task.isCancelled else { return }
            await operation()
        }
        return true
    }
}
