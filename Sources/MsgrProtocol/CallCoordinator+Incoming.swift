import Foundation
import MsgrCore

/// The receive side of `CallCoordinator` (MSGR-8.3-IOS): what each decrypted call step does. `EnvelopeProcessor`
/// calls `receive` once per committed `call` envelope, before the envelope is acked.
public extension CallCoordinator {
    func receive(_ signal: IncomingCallSignal) async {
        guard !isShutdown else { return }
        let content = signal.content
        switch content.type {
        case .offer:
            await receiveOffer(signal)
        case .answer:
            await receiveAnswer(signal)
        case .ice:
            await receiveCandidates(signal)
        case .hangup:
            await receiveHangup(signal)
        case .busy:
            guard isActive(signal), active?.session.direction == .outgoing else { return }
            await finish(content.callId, reason: .busy, notifyPeer: false)
        }
    }
}

extension CallCoordinator {
    /// Whether `signal` belongs to the active call: same `callId` AND from that call's peer.
    func isActive(_ signal: IncomingCallSignal) -> Bool {
        guard let call = active else { return false }
        return call.session.callId == signal.content.callId && call.session.peerAci == signal.sourceAci
    }

    /// A stale offer is missed (never rung, no media); a second call while one is active gets one `busy`; otherwise
    /// the offer rings until Accept / Decline.
    private func receiveOffer(_ signal: IncomingCallSignal) async {
        let content = signal.content
        let callId = content.callId
        let age = clock.now().timeIntervalSince1970 - TimeInterval(signal.serverTimestamp) / 1000
        if age > Self.staleOfferAge {
            guard !reportedMissed.contains(callId) else { return }
            reportedMissed.insert(callId)
            publish(.missed(
                callId: callId,
                peerAci: signal.sourceAci,
                video: content.video,
                offeredAt: signal.serverTimestamp
            ))
            return
        }
        if let call = active {
            // The same offer redelivered for the active call changes nothing.
            guard call.session.callId != callId, !answeredBusy.contains(callId) else { return }
            answeredBusy.insert(callId)
            if let busy = CallContent.busy(callId: callId, video: content.video) {
                try? await signaling.sendCall(busy, to: signal.sourceAci)
            }
            return
        }
        guard !answeredBusy.contains(callId), !reportedMissed.contains(callId),
              await signaling.allowsCall(with: signal.sourceAci),
              !isShutdown, active == nil,
              let sdp = content.sdp
        else { return }
        let session = CallSession(
            callId: callId,
            peerAci: signal.sourceAci,
            direction: .incoming,
            video: content.video
        )
        var ringing = ActiveCall(session: session, phase: .incomingRinging, remoteOffer: sdp)
        ringing.offeredAt = signal.serverTimestamp
        active = ringing
        publish(.incoming(session))
    }

    /// The answer to this device's ringing offer: set it, then the candidates it trickled meanwhile.
    private func receiveAnswer(_ signal: IncomingCallSignal) async {
        guard isActive(signal), var call = active, call.session.direction == .outgoing,
              !call.answerReceived, !call.remoteDescriptionSet, let sdp = signal.content.sdp, let peer = call.peer
        else { return }
        let callId = call.session.callId
        call.answerReceived = true
        active = call
        await stopRingback(callId)
        guard active?.session.callId == callId else { return }
        setPhase(.connecting, callId: callId)
        do {
            try await peer.setRemoteDescription(sdp, isOffer: false)
        } catch {
            await finish(callId, reason: .failed, notifyPeer: true)
            return
        }
        await remoteDescriptionSet(callId)
    }

    /// Trickled candidates: added now when the remote description is set, held until then otherwise.
    private func receiveCandidates(_ signal: IncomingCallSignal) async {
        guard isActive(signal), var call = active, let candidates = signal.content.candidates else { return }
        guard call.remoteDescriptionSet, let peer = call.peer else {
            call.pendingRemote.append(contentsOf: candidates)
            active = call
            return
        }
        for candidate in candidates {
            try? await peer.addCandidate(candidate)
        }
    }

    /// The peer ended the call: media released, `.ended`; an incoming call that only rang is also `.missed`.
    private func receiveHangup(_ signal: IncomingCallSignal) async {
        guard isActive(signal), let call = active else { return }
        let callId = call.session.callId
        let unanswered = call.session.direction == .incoming && call.phase == .incomingRinging
        let timedOut = signal.content.reason == CallEndReasonWire.timeout.rawValue
        await finish(callId, reason: timedOut ? .timeout : .hangup, notifyPeer: false)
        if unanswered, !reportedMissed.contains(callId) {
            reportedMissed.insert(callId)
            publish(.missed(
                callId: callId,
                peerAci: call.session.peerAci,
                video: call.session.video,
                offeredAt: call.offeredAt
            ))
        }
    }
}
