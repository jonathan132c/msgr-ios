import Foundation
import MsgrCore

/// How the call coordinator sends call steps and asks whether a peer may be called (MSGR-8.3-IOS). Production:
/// `MessageSender` (`MessageSender+Call`), so every step rides the peer's Signal session in envelope type `call`.
public protocol CallSignaling: Sendable {
    /// Encrypts and submits `call` to every device of `aci`; `.conversationNotAccepted` for a pending or blocked peer.
    func sendCall(_ call: CallContent, to aci: String) async throws(MessageSendFailure)
    /// Whether `aci`'s direct conversation is accepted and unblocked (no call rings from, or goes to, anyone else).
    func allowsCall(with aci: String) async -> Bool
}

extension MessageSender: CallSignaling {}

/// One call as its consumers see it (MSGR-8.3-IOS): the active-session presentation contract MSGR-8.4-IOS (video),
/// MSGR-8.5-IOS (CallKit) and MSGR-8.6-IOS (history / minimize) build on. `peerAci` stays in the shell, which maps it
/// to a conversation title; the call screen never receives it.
public struct CallSession: Equatable, Sendable {
    public let callId: String
    public let peerAci: String
    public let direction: CallDirection
    public let video: Bool

    public init(callId: String, peerAci: String, direction: CallDirection, video: Bool) {
        self.callId = callId
        self.peerAci = peerAci
        self.direction = direction
        self.video = video
    }
}

/// What the coordinator publishes, every case scoped to one `callId` (MSGR-8.3-IOS). Consumers (the shell's call
/// presenter now; CallKit and call history later) react to these instead of keeping a state machine of their own.
public enum CallEvent: Equatable, Sendable {
    /// This device is placing `session`: present the call screen (a call that cannot be placed follows with
    /// `.ended(.failed)`).
    case outgoing(CallSession)
    /// A fresh offer for `session` arrived while idle: present it for Accept / Decline.
    case incoming(CallSession)
    /// The call's phase changed.
    case phase(callId: String, CallPhase)
    /// The peer connection selected a candidate pair: relayed or direct.
    case transport(callId: String, CallTransportState)
    /// The outgoing audio track was muted or unmuted.
    case muted(callId: String, Bool)
    /// Actual local outgoing ringback playback, including audio-session interruptions and refused starts.
    case ringback(callId: String, Bool)
    /// A video call's camera changed (MSGR-8.4-IOS): on, off, or denied. `.on` is published only after the peer
    /// connection's video track was enabled with access granted.
    case camera(callId: String, CallCameraState)
    /// A video call's capture camera changed (Flip camera, MSGR-8.4-IOS).
    case facing(callId: String, CameraFacing)
    /// The call ended (either side, busy, or failure); its media is released.
    case ended(callId: String, CallEndReason)
    /// An offer that was never answered here: stale on arrival (older than 60 s), or hung up by the caller while it
    /// rang. Published once per `callId`. MSGR-8.8-IOS's `CallHistoryRecorder` persists it: `video` is the offer's
    /// media kind (a missed voice vs video call) and `offeredAt` the offer envelope's relay timestamp in ms (nil when
    /// unknown), so a stale offer drained hours later is dated when it was placed, not when it was read.
    case missed(callId: String, peerAci: String, video: Bool = false, offeredAt: Int64? = nil)
}

/// Why `CallCoordinator.startVoiceCall` / `startVideoCall` placed no call. Payload-free.
public enum CallStartFailure: Error, Equatable, Sendable {
    /// Another call is active.
    case callInProgress
    /// The conversation is a pending message request, blocked, or not a 1:1 chat.
    case notAllowed
    /// `GET /calling/turn` failed, so no peer connection was created.
    case turnUnavailable
    /// The peer connection or its offer could not be created.
    case peerConnectionFailed
    /// The offer could not be sent.
    case signalingFailed
}
