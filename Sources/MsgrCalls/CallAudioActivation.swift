#if os(iOS)
    import AVFoundation
    import Foundation
    @preconcurrency import WebRTC

    /// The `RTCAudioSession` calls call-audio switching makes: the real session in production
    /// (`RTCCallAudioSession`), a recording one in tests, so the order of configuration and activation is pinned per
    /// instance instead of through the process-wide session.
    protocol CallAudioSessionDriving: AnyObject, Sendable {
        /// Play-and-record in the call kind's mode, never activating the session.
        func configure(video: Bool) throws
        /// Manual audio, off: CallKit owns activation from now on.
        func useManualAudio()
        /// Hands CallKit's `didActivate` to WebRTC and enables call audio.
        func deliverActivation()
        /// Hands the same, still-current activation to WebRTC again after the session was configured for the call.
        func redeliverActivation()
        /// Hands CallKit's `didDeactivate` to WebRTC and disables call audio.
        func deliverDeactivation()
        /// Disables call audio without touching activation (a call ended before the system deactivates).
        func disableAudio()
        /// The app's own activation, used only while CallKit does not own the session.
        func setActive(_ active: Bool)
    }

    /// Call-audio switching over one `CallAudioSessionDriving` (MSGR-8.5-IOS, extracted for MSGR-8.12-IOS).
    ///
    /// Once CallKit owns the session (`useSystemActivation`), the app never activates or deactivates it: call audio is
    /// on only from CallKit's `didActivate` until its `didDeactivate` or the call's end. `@unchecked Sendable`: the
    /// lock serializes every state change and the session calls it makes.
    ///
    /// MSGR-8.12-IOS (one-way audio on the answer path): an outgoing call configures the session before CallKit
    /// activates it, but an answered one is fulfilled at once, so `didActivate` can land before the accept has built
    /// the peer connection that configures the session (a lock-screen answer of a PushKit placeholder even before the
    /// offer was pulled). Whatever the order, WebRTC sees the activation AFTER the call's configuration: a
    /// configuration while an activation is current and nothing was configured since it re-delivers it — once per
    /// CallKit activation. `didDeactivate` and the call's own stop clear it, so a later call never inherits a stale
    /// activation (CallKit can deliver one call's `didDeactivate` after the next call was reported). Nothing here ever
    /// activates a system-owned session.
    final class CallAudioActivation: @unchecked Sendable {
        private let lock = NSLock()
        private let session: any CallAudioSessionDriving
        private var systemOwned = false
        /// CallKit's activation is current (between `didActivate` and `didDeactivate` / the call's stop).
        private var active = false
        /// The session was configured since call audio last went off, so WebRTC already saw it configured.
        private var configured = false

        init(session: any CallAudioSessionDriving) {
            self.session = session
        }

        /// Whether CallKit owns the audio session; set once, never cleared.
        var isSystemOwned: Bool {
            lock.withLock { systemOwned }
        }

        /// True the first time only: CallKit owns activation from now on.
        func useSystemActivation() -> Bool {
            lock.withLock {
                guard !systemOwned else { return false }
                systemOwned = true
                session.useManualAudio()
                return true
            }
        }

        func configure(video: Bool) throws {
            try lock.withLock {
                try session.configure(video: video)
                if active, !configured {
                    session.redeliverActivation()
                }
                configured = true
            }
        }

        func systemActivated() {
            lock.withLock {
                active = true
                session.deliverActivation()
            }
        }

        func systemDeactivated() {
            lock.withLock {
                active = false
                configured = false
                session.deliverDeactivation()
            }
        }

        func stopCallAudio() {
            lock.withLock {
                active = false
                configured = false
                session.disableAudio()
            }
        }

        /// The app's own activation for a peer or ringback lease; a no-op while CallKit owns the session.
        func activate() {
            lock.withLock {
                guard !systemOwned else { return }
                session.setActive(true)
            }
        }

        func deactivate() {
            lock.withLock {
                guard !systemOwned else { return }
                session.setActive(false)
            }
        }
    }

    /// The process's `RTCAudioSession`. Nothing here logs.
    final class RTCCallAudioSession: CallAudioSessionDriving, @unchecked Sendable {
        /// Defaults follow the call kind without overriding an explicitly selected Bluetooth/wired route.
        func configure(video: Bool) throws {
            let session = RTCAudioSession.sharedInstance()
            session.lockForConfiguration()
            defer { session.unlockForConfiguration() }
            let policy = WebRTCAudio.routing(video: video)
            // The audio unit reapplies this configuration when it starts. Keep its defaults aligned with local
            // playback, so enabling WebRTC cannot silently move a voice call's ringback onto the speaker.
            let configuration = RTCAudioSessionConfiguration.webRTC()
            configuration.category = AVAudioSession.Category.playAndRecord.rawValue
            configuration.mode = policy.mode.rawValue
            configuration.categoryOptions = policy.options
            RTCAudioSessionConfiguration.setWebRTC(configuration)
            let native = AVAudioSession.sharedInstance()
            guard native.category != .playAndRecord || native.mode != policy.mode
                || native.categoryOptions != policy.options else { return }
            try session.setCategory(.playAndRecord, with: policy.options)
            try session.setMode(policy.mode)
        }

        func useManualAudio() {
            let session = RTCAudioSession.sharedInstance()
            session.useManualAudio = true
            session.isAudioEnabled = false
        }

        func deliverActivation() {
            let session = RTCAudioSession.sharedInstance()
            session.audioSessionDidActivate(AVAudioSession.sharedInstance())
            session.isAudioEnabled = true
        }

        func redeliverActivation() {
            let session = RTCAudioSession.sharedInstance()
            let native = AVAudioSession.sharedInstance()
            session.lockForConfiguration()
            defer { session.unlockForConfiguration() }
            // Balanced: WebRTC counts external activations, so the re-delivery leaves the count where one would.
            session.audioSessionDidDeactivate(native)
            session.audioSessionDidActivate(native)
            session.isAudioEnabled = true
        }

        func deliverDeactivation() {
            let session = RTCAudioSession.sharedInstance()
            session.audioSessionDidDeactivate(AVAudioSession.sharedInstance())
            session.isAudioEnabled = false
        }

        func disableAudio() {
            RTCAudioSession.sharedInstance().isAudioEnabled = false
        }

        func setActive(_ active: Bool) {
            let session = RTCAudioSession.sharedInstance()
            session.lockForConfiguration()
            defer { session.unlockForConfiguration() }
            try? session.setActive(active)
        }
    }
#endif
