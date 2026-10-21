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

    /// The shared `RTCAudioSession`: play-and-record in voice-chat mode while a call is up (moved here from
    /// WebRTCPeerConnector.swift). MSGR-8.5-IOS: once CallKit owns the audio session (`useSystemActivation`), WebRTC
    /// runs in manual-audio mode — the app never activates or deactivates the session itself, and call audio is
    /// enabled only from CallKit's `didActivate` until its `didDeactivate` or the call's end. Nothing here logs.
    enum WebRTCAudio {
        static let ownership = CallAudioSessionOwnership(activate: { activate() }, deactivate: { deactivate() })
        private static let systemOwned = SystemOwnership()

        static func activate() {
            let session = RTCAudioSession.sharedInstance()
            session.lockForConfiguration()
            defer { session.unlockForConfiguration() }
            try? session.setCategory(.playAndRecord, with: [.allowBluetooth])
            try? session.setMode(.voiceChat)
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
            let session = RTCAudioSession.sharedInstance()
            session.useManualAudio = true
            session.isAudioEnabled = false
        }

        static func systemActivated() {
            let session = RTCAudioSession.sharedInstance()
            session.audioSessionDidActivate(AVAudioSession.sharedInstance())
            session.isAudioEnabled = true
        }

        static func systemDeactivated() {
            let session = RTCAudioSession.sharedInstance()
            session.audioSessionDidDeactivate(AVAudioSession.sharedInstance())
            session.isAudioEnabled = false
        }

        static func stopCallAudio() {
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
