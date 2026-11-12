import Foundation

/// Local outgoing-call progress audio, implemented by the iOS media stack, never by a view.
/// Notifications describe actual playback (including activation changes and refused starts), in order.
public protocol CallRingbackPlaying: Sendable {
    /// Requests one repeating tone. Returns without waiting for system activation; duplicate requests are harmless.
    /// An already cancelled start must finish its playback stream without changing the current request or ownership.
    func start(callId: String, video: Bool, playback: AsyncStream<Bool>.Continuation) async
    /// The caller cancels the task owning start before stopping, invalidating even a start still suspended upstream.
    /// On return this call's playback is stopped. An obsolete id must never stop a newer call's player or release its
    /// audio ownership. Implementations need not retain completed call ids to reject cancelled starts.
    func stop(callId: String) async
}

/// No native audio stack (package tests and previews). It never claims playback.
public struct UnavailableCallRingback: CallRingbackPlaying {
    public init() {}

    public func start(callId _: String, video _: Bool, playback: AsyncStream<Bool>.Continuation) async {
        playback.finish()
    }

    public func stop(callId _: String) async {}
}
