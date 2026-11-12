#if os(iOS)
    import AVFoundation
    import Foundation
    import MsgrProtocol

    /// A native backend seam. All access is serialized by the ringback player's lock, including session callbacks.
    protocol RingbackAudioPlaying: AnyObject {
        var isPlaying: Bool { get }
        var onStopped: (@Sendable () -> Void)? { get set }
        func play() -> Bool
        func stop()
    }

    /// The native looping buffer; volume remains the call session's system volume.
    final class RingbackAudioPlayer: NSObject, RingbackAudioPlaying {
        let player: AVAudioPlayer
        private let callbackLock = NSLock()
        private var stoppedCallback: (@Sendable () -> Void)?

        var onStopped: (@Sendable () -> Void)? {
            get { callbackLock.withLock { stoppedCallback } }
            set { callbackLock.withLock { stoppedCallback = newValue } }
        }

        init(data: Data = RingbackTone.wave()) throws {
            player = try AVAudioPlayer(data: data)
            super.init()
            player.delegate = self
            player.numberOfLoops = -1
            player.prepareToPlay()
        }

        var isPlaying: Bool {
            player.isPlaying
        }

        func play() -> Bool {
            player.play()
        }

        func stop() {
            player.stop()
        }
    }

    /// Keep delegate isolation from making the lock-serialized backend implicitly main-actor isolated.
    extension RingbackAudioPlayer: AVAudioPlayerDelegate {
        nonisolated func audioPlayerDidFinishPlaying(_: AVAudioPlayer, successfully _: Bool) {
            onStopped?()
        }

        nonisolated func audioPlayerDecodeErrorDidOccur(_: AVAudioPlayer, error _: (any Error)?) {
            onStopped?()
        }
    }

    /// A callId-scoped request survives audio deactivation. The coordinator cancels its start task before stopping,
    /// so a late start is rejected without retaining the ids of completed calls in this process-wide player.
    /// `@unchecked Sendable`: the lock serializes every backend, lease and notification operation.
    final class WebRTCRingbackPlayer: CallRingbackPlaying, @unchecked Sendable {
        private struct Request {
            let callId: String
            let playback: AsyncStream<Bool>.Continuation
            let lease: UUID
            var backend: (any RingbackAudioPlaying)?
            var playing = false
        }

        private let lock = NSLock()
        private let ownership: CallAudioSessionOwnership
        private let configure: @Sendable (Bool) throws -> Void
        private let makePlayer: @Sendable () throws -> any RingbackAudioPlaying
        private var request: Request?
        private var available = true
        private var interrupted = false
        private var interruptionObserver: (any NSObjectProtocol)?

        init(
            ownership: CallAudioSessionOwnership,
            configure: @escaping @Sendable (Bool) throws -> Void,
            makePlayer: @escaping @Sendable () throws -> any RingbackAudioPlaying = { try RingbackAudioPlayer() },
            observeInterruptions: Bool = true
        ) {
            self.ownership = ownership
            self.configure = configure
            self.makePlayer = makePlayer
            if observeInterruptions {
                interruptionObserver = NotificationCenter.default.addObserver(
                    forName: AVAudioSession.interruptionNotification, object: nil, queue: nil
                ) { [weak self] notification in
                    guard let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                          let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
                    self?.setInterrupted(type == .began)
                }
            }
        }

        deinit {
            if let interruptionObserver {
                NotificationCenter.default.removeObserver(interruptionObserver)
            }
            if let request {
                request.backend?.stop()
                request.playback.finish()
                ownership.release(request.lease)
            }
        }

        func start(callId: String, video: Bool, playback: AsyncStream<Bool>.Continuation) async {
            begin(callId: callId, video: video, playback: playback)
        }

        private func begin(callId: String, video: Bool, playback: AsyncStream<Bool>.Continuation) {
            lock.withLock {
                // Cancellation belongs to the scheduled start, even if it reaches this lock after stop returned.
                // If cancellation races this check, stop takes the same lock and clears the request before returning.
                guard !Task.isCancelled else {
                    playback.finish()
                    return
                }
                if let current = request {
                    guard current.callId != callId else {
                        playback.finish()
                        return
                    }
                    // The coordinator may place the next call while the previous close is suspended. Replace the
                    // old request atomically; its delayed stop/delegate callback must not touch this new owner.
                    clear()
                }
                do {
                    try configure(video)
                } catch {
                    playback.yield(false)
                    playback.finish()
                    return
                }
                request = Request(callId: callId, playback: playback, lease: ownership.acquire())
                reconcile()
            }
        }

        func stop(callId: String) async {
            end(callId: callId)
        }

        private func end(callId: String) {
            lock.withLock {
                guard request?.callId == callId else { return }
                clear()
            }
        }

        /// System deactivation is temporary. Only a still-waiting request may resume on activation.
        func setAudioAvailable(_ on: Bool) {
            lock.withLock {
                available = on
                reconcile()
            }
        }

        func setInterrupted(_ on: Bool) {
            lock.withLock {
                interrupted = on
                reconcile()
            }
        }

        /// Synchronous CallKit end/reset switch, before its eventual didDeactivate callback.
        func stopCallAudio() {
            lock.withLock {
                available = false
                clear()
            }
        }

        /// Called only under the lock. There is at most one native player and one ringback lease.
        private func reconcile() {
            guard var current = request else { return }
            if available, !interrupted {
                if current.backend == nil {
                    current.backend = try? makePlayer()
                    let callId = current.callId
                    current.backend?.onStopped = { [weak self] in self?.backendStopped(callId: callId) }
                }
                if current.backend?.isPlaying != true {
                    let started = current.backend?.play() == true
                    current.playing = started && current.backend?.isPlaying == true
                } else {
                    current.playing = true
                }
            } else {
                current.backend?.stop()
                current.playing = false
            }
            request = current
            current.playback.yield(current.playing)
        }

        private func backendStopped(callId: String) {
            lock.withLock {
                guard var current = request, current.callId == callId,
                      current.backend?.isPlaying != true else { return }
                current.playing = false
                request = current
                current.playback.yield(false)
            }
        }

        private func clear() {
            guard let current = request else { return }
            request = nil
            current.backend?.stop()
            current.playback.yield(false)
            current.playback.finish()
            ownership.release(current.lease)
        }
    }

    extension WebRTCPeerConnections: CallRingbackPlaying {
        public func start(callId: String, video: Bool, playback: AsyncStream<Bool>.Continuation) async {
            await WebRTCAudio.ringback.start(callId: callId, video: video, playback: playback)
        }

        public func stop(callId: String) async {
            await WebRTCAudio.ringback.stop(callId: callId)
        }
    }
#endif
