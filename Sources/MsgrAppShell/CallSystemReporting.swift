import Foundation

/// What the system call UI shows for one call (MSGR-8.5-IOS): the fields of a `CXCallUpdate` msgr sets. Never an aci
/// or a number — `displayName` is the peer's local conversation title ("Unknown" without one) or, for a content-free
/// VoIP push whose caller is not known yet, `CallKitBridge.placeholderName`.
struct CallSystemUpdate: Equatable, Sendable {
    var displayName: String
    var hasVideo: Bool
}

/// Why a call left the system call UI (CallKit's `CXCallEndedReason`, the subset msgr reports).
enum CallSystemEndReason: Equatable, Sendable {
    /// The call could not be set up: the push's pull failed, the offer never arrived or did not decrypt.
    case failed
    /// The peer ended it (hangup, busy) — or this side's in-app End, which CallKit shows the same way.
    case remoteEnded
    /// It rang out unanswered: a stale offer (missed), or the caller's timeout.
    case unanswered
}

/// The system call UI (MSGR-8.5-IOS). Production: `CallKitProviderAdapter` — `CXProvider` + `CXCallController`, iOS
/// only. Tests record. Everything is keyed by the CallKit UUID `CallKitBridge` assigns; nothing here sees a callId,
/// an aci, an SDP or a token.
@MainActor
protocol CallSystemReporting: AnyObject {
    /// Reports a new incoming call — at once, inside the PushKit delegate call for a VoIP push. Reporting a UUID the
    /// system already knows creates no second call (CallKit refuses it as a duplicate).
    func reportIncoming(_ uuid: UUID, update: CallSystemUpdate)
    /// A VoIP push while no bridge can be built (no reporter-backed bridge, no readable credential): PushKit still
    /// requires a report, so a placeholder is reported and ended at once as failed.
    func reportUnavailable()
    /// Updates a reported call (the placeholder learning its caller's local name).
    func reportUpdate(_ uuid: UUID, update: CallSystemUpdate)
    /// Asks the system to start an outgoing call this device placed (a `CXStartCallAction` transaction), so CallKit
    /// owns its audio session like an incoming one.
    func requestStart(_ uuid: UUID, update: CallSystemUpdate)
    /// An outgoing call connected.
    func reportConnected(_ uuid: UUID)
    /// A call ended without a CallKit action (the peer, a failure, an in-app End, a stale offer).
    func reportEnded(_ uuid: UUID, reason: CallSystemEndReason)
    /// Mirrors an in-app mute change into the system UI (a `CXSetMutedCallAction` transaction).
    func requestMuted(_ muted: Bool, uuid: UUID)
    /// The in-app Accept, as a `CXAnswerCallAction` transaction: the system then activates the call's audio session
    /// (`didActivate`) and performs the answer through `CallSystemActionHandling.perform`. When the system refuses the
    /// transaction the adapter performs the action itself, so Accept never does nothing.
    func requestAnswer(_ uuid: UUID)
    /// The in-app End, as a `CXEndCallAction` transaction (same fallback as `requestAnswer`).
    func requestEnd(_ uuid: UUID)
}

/// What the system asks of a call (`CXProviderDelegate`'s actions), handed to `CallKitBridge.perform(_:)`.
enum CallSystemAction: Equatable, Sendable {
    case start(UUID)
    case answer(UUID)
    case end(UUID)
    case setMuted(UUID, Bool)
}

/// The receiving side of the system call UI's callbacks (`CallKitBridge`), as the iOS adapters see it.
@MainActor
protocol CallSystemActionHandling: AnyObject {
    /// A content-free VoIP push arrived: report a call NOW, then pull. Returns the UUID reported.
    @discardableResult
    func receiveVoIPPush() -> UUID
    /// A provider action; false fails it (an unknown UUID never reaches the coordinator).
    func perform(_ action: CallSystemAction) -> Bool
    /// `providerDidReset`: every call is gone from the system UI.
    func providerDidReset()
    /// `provider(_:didActivate:)`.
    func systemAudioActivated()
    /// `provider(_:didDeactivate:)`.
    func systemAudioDeactivated()
    /// The system refused to show `uuid` (Do Not Disturb, a blocked caller, a filter): it is not on screen.
    func systemRefused(_ uuid: UUID)
}
