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

        /// A refused configuration is retried by the call's peer connection, which then re-delivers the activation.
        public func prepareForAnswer(video: Bool) {
            try? WebRTCAudio.configure(video: video)
        }

        /// MSGR-8.11-IOS: configured, never activated; a throw is retried by the peer connection and the ringback.
        public func prepareCallAudio(video: Bool) {
            try? WebRTCAudio.configure(video: video)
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
    /// enabled only from CallKit's `didActivate` until its `didDeactivate` or the call's end. The state lives in
    /// `CallAudioActivation` (MSGR-8.12-IOS). Nothing here logs.
    enum WebRTCAudio {
        static let ownership = CallAudioSessionOwnership(activate: { activate() }, deactivate: { deactivate() })
        static let ringback = WebRTCRingbackPlayer(ownership: ownership, configure: { try configure(video: $0) })
        /// The process's one activation state over the shared `RTCAudioSession`.
        static let activation = CallAudioActivation(session: RTCCallAudioSession())

        /// Defaults follow the call kind without overriding an explicitly selected Bluetooth/wired route.
        static func configure(video: Bool) throws {
            try activation.configure(video: video)
        }

        static func routing(video: Bool) -> (mode: AVAudioSession.Mode, options: AVAudioSession.CategoryOptions) {
            (video ? .videoChat : .voiceChat, video ? [.allowBluetooth, .defaultToSpeaker] : [.allowBluetooth])
        }

        static func activate() {
            activation.activate()
        }

        static func deactivate() {
            activation.deactivate()
        }

        /// CallKit owns activation from now on: manual audio, off until `systemActivated`.
        static func useSystemActivation() {
            guard activation.useSystemActivation() else { return }
            ringback.setAudioAvailable(false)
        }

        static func systemActivated() {
            activation.systemActivated()
            ringback.setAudioAvailable(true)
        }

        static func systemDeactivated() {
            ringback.setAudioAvailable(false)
            activation.systemDeactivated()
        }

        static func stopCallAudio() {
            ringback.stopCallAudio()
            activation.stopCallAudio()
        }
    }
#endif
