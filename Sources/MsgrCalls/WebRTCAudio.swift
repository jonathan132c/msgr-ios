#if os(iOS)
    import AVFoundation
    import Foundation
    import MsgrProtocol
    @preconcurrency import WebRTC

    /// MSGR-8.5-IOS: the shell's CallKit bridge switches call audio through the media stack it was handed.
    extension WebRTCPeerConnections: CallAudioSessionControlling {
        public func useSystemActivation() {
            WebRTCAudio.useSystemActivation()
        }

        public func systemActivated() {
            WebRTCAudio.systemActivated()
        }

        public func systemDeactivated() {
            WebRTCAudio.systemDeactivated()
        }

        public func stopCallAudio() {
            WebRTCAudio.stopCallAudio()
        }
    }

    /// The shared `RTCAudioSession`: play-and-record in voice/video-chat mode while a call is up (moved here from
    /// WebRTCPeerConnector.swift). MSGR-8.5-IOS: once CallKit owns the audio session (`useSystemActivation`), WebRTC
    /// runs in manual-audio mode — the app never activates or deactivates the session itself, and call audio is
    /// enabled only from CallKit's `didActivate` until its `didDeactivate` or the call's end. Nothing here logs.
    enum WebRTCAudio {
        static let ownership = CallAudioSessionOwnership(activate: { activate() }, deactivate: { deactivate() })
        static let ringback = WebRTCRingbackPlayer(ownership: ownership, configure: { try configure(video: $0) })
        private static let systemOwned = SystemOwnership()

        /// Defaults follow the call kind without overriding an explicitly selected Bluetooth/wired route.
        static func configure(video: Bool) throws {
            let session = RTCAudioSession.sharedInstance()
            session.lockForConfiguration()
            defer { session.unlockForConfiguration() }
            let policy = routing(video: video)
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

        static func routing(video: Bool) -> (mode: AVAudioSession.Mode, options: AVAudioSession.CategoryOptions) {
            (video ? .videoChat : .voiceChat, video ? [.allowBluetooth, .defaultToSpeaker] : [.allowBluetooth])
        }

        static func activate() {
            let session = RTCAudioSession.sharedInstance()
            session.lockForConfiguration()
            defer { session.unlockForConfiguration() }
            if !systemOwned.isOn {
                try? session.setActive(true)
            }
        }

        static func deactivate() {
            guard !systemOwned.isOn else { return }
            let session = RTCAudioSession.sharedInstance()
            session.lockForConfiguration()
            defer { session.unlockForConfiguration() }
            try? session.setActive(false)
        }

        /// CallKit owns activation from now on: manual audio, off until `systemActivated`.
        static func useSystemActivation() {
            guard systemOwned.turnOn() else { return }
            ringback.setAudioAvailable(false)
            let session = RTCAudioSession.sharedInstance()
            session.useManualAudio = true
            session.isAudioEnabled = false
        }

        static func systemActivated() {
            let session = RTCAudioSession.sharedInstance()
            session.audioSessionDidActivate(AVAudioSession.sharedInstance())
            session.isAudioEnabled = true
            ringback.setAudioAvailable(true)
        }

        static func systemDeactivated() {
            ringback.setAudioAvailable(false)
            let session = RTCAudioSession.sharedInstance()
            session.audioSessionDidDeactivate(AVAudioSession.sharedInstance())
            session.isAudioEnabled = false
        }

        static func stopCallAudio() {
            ringback.stopCallAudio()
            RTCAudioSession.sharedInstance().isAudioEnabled = false
        }

        /// Whether CallKit owns the audio session; set once, never cleared.
        private final class SystemOwnership: @unchecked Sendable {
            private let lock = NSLock()
            private var on = false

            var isOn: Bool {
                lock.withLock { on }
            }

            /// True the first time only.
            func turnOn() -> Bool {
                lock.withLock {
                    defer { on = true }
                    return !on
                }
            }
        }
    }
#endif
