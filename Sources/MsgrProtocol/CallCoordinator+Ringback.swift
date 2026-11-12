import Foundation

extension CallCoordinator {
    /// Signaling is already out. Audio activation and playback never delay offer delivery or camera negotiation.
    func requestRingback(_ callId: String) {
        guard var call = active, call.session.callId == callId, call.awaitingAnswer,
              call.session.direction == .outgoing, call.ringbackTask == nil else { return }
        let (stream, playback) = AsyncStream<Bool>.makeStream(bufferingPolicy: .unbounded)
        let player = ringback
        let video = call.session.video
        call.ringbackTask = Task { [weak self] in
            // ringbackStop cancels this task before stopping, including when start has not reached native playback.
            await player.start(callId: callId, video: video, playback: playback)
            for await playing in stream {
                await self?.ringbackChanged(playing, callId: callId)
            }
        }
        active = call
    }

    private func ringbackChanged(_ playing: Bool, callId: String) {
        guard var call = active, call.session.callId == callId, call.awaitingAnswer,
              call.ringbackPlaying != playing else { return }
        call.ringbackPlaying = playing
        active = call
        publish(.ringback(callId: callId, playing))
    }

    /// Invalidates intent before suspension. Concurrent answer/connected/end paths join the same stop operation.
    func stopRingback(_ callId: String) async {
        guard var call = active, call.session.callId == callId else { return }
        call.awaitingAnswer = false
        let stop = ringbackStop(for: call)
        call.ringbackStopTask = stop
        active = call
        await stop?.value
        ringbackStops[callId] = nil
        guard var current = active, current.session.callId == callId else { return }
        if current.ringbackPlaying {
            current.ringbackPlaying = false
            active = current
            publish(.ringback(callId: callId, false))
        }
    }

    /// Also used after `finish` detached the call, so stale cleanup remains scoped to its original id.
    func ringbackStop(for call: ActiveCall) -> Task<Void, Never>? {
        if let stop = call.ringbackStopTask ?? ringbackStops[call.session.callId] {
            return stop
        }
        guard let task = call.ringbackTask else { return nil }
        task.cancel()
        let player = ringback
        let callId = call.session.callId
        let stop = Task { await player.stop(callId: callId) }
        ringbackStops[callId] = stop
        return stop
    }

    /// A hangup can detach `active` before teardown arrives. Never dismiss its UI while that stop is in flight.
    func waitForRingbackStops() async {
        let pending = Array(ringbackStops.values)
        for stop in pending {
            await stop.value
        }
    }
}

public extension CallCoordinator {
    /// Actual progress-audio state, never inferred from the call phase or a requested start.
    var isRingbackPlaying: Bool {
        active?.ringbackPlaying ?? false
    }
}
