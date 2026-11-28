import Foundation

/// Who switches call audio on and off when the system call UI owns the audio session (MSGR-8.5-IOS). With CallKit the
/// app never activates the audio session itself: CallKit does, and reports it through `provider(_:didActivate:)` /
/// `provider(_:didDeactivate:)`. The media stack (MsgrCalls' WebRTC adapter, iOS only) conforms; the shell's CallKit
/// bridge drives it, so call audio runs ONLY between `systemActivated()` and `systemDeactivated()` / `stopCallAudio()`.
public protocol CallAudioSessionControlling: Sendable {
    /// From now on the system activates the audio session: keep call audio off until `systemActivated()`. Idempotent.
    func useSystemActivation()
    /// MSGR-8.12-IOS: the system is about to answer a call. Configure the session for it NOW, before the answer is
    /// fulfilled and the system activates the session — as an outgoing call already is — never activating it here.
    func prepareForAnswer(video: Bool)
    /// MSGR-8.11-IOS: sets the call audio session's category, mode and options for a voice or video call WITHOUT
    /// activating it, so the session CallKit activates for an outgoing call is already the call's (CallKit's contract:
    /// configure before the start action is fulfilled). A failure is not fatal: the next configuration retries it.
    func prepareCallAudio(video: Bool)
    /// The system activated the audio session for a call: start call audio.
    func systemActivated()
    /// The system deactivated the audio session: stop call audio.
    func systemDeactivated()
    /// A call ended (either side, a reset, a failure): stop call audio now, before the system deactivates.
    func stopCallAudio()
}
