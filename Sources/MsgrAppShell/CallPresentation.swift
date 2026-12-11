import Foundation
import MsgrCallFeature
import MsgrProtocol
import Observation
import SwiftUI

/// The active-session presentation (MSGR-8.3-IOS): the shell's ONE consumer of the call coordinator's `callId`-scoped
/// events that turns them into the call screen. It shows `CallScreenView` full screen when a call is placed
/// (`.outgoing`) or a fresh offer rings (`.incoming`), forwards every later event of THAT call to its `CallModel`, and
/// dismisses it when the call ends. MSGR-8.4-IOS (video), MSGR-8.5-IOS (CallKit) and MSGR-8.6-IOS (minimize / history)
/// extend this presenter and the same coordinator instead of building another. MSGR-8.6-IOS: Minimize call hides the
/// full-screen call behind the green banner (`minimized`) and the banner's tap shows the SAME `CallModel` again; a
/// voice and a video call go through this one presenter, and their `.ended` — local End or the peer's hangup, both
/// through the coordinator — clears the screen and the banner at once.
///
/// It never hands the screen an aci: the peer's name comes from its direct conversation's title ("Unknown" without
/// one) and the tile tint from that conversation's id, as in the chat list.
@MainActor
@Observable
public final class CallPresentation {
    /// The registered device's presenter, so the conversation screens' messaging can place a call through it.
    public static var current: CallPresentation?

    /// What a peer looks like on the call screen.
    public struct Peer: Equatable, Sendable {
        public let name: String
        public let tintIndex: Int

        public init(name: String, tintIndex: Int) {
            self.name = name
            self.tintIndex = tintIndex
        }
    }

    /// The active call's screen model; nil when no call is up. It lives from the call's `.outgoing` / `.incoming` to
    /// its `.ended`, whether it is shown full screen or minimized (MSGR-8.6-IOS) — so returning to a minimized call
    /// shows this SAME model and never asks the coordinator for another session or peer connection.
    public private(set) var screen: CallModel?

    /// MSGR-8.6-IOS: whether the active call is minimized — its full-screen presentation dismissed, the green banner up
    /// over the tabs. Cleared by `restore()`, by the call's `.ended` (a local End or the peer's hangup), by a new call
    /// and by `stop()`, so a banner never outlives its call.
    public private(set) var minimized = false

    /// The call shown full screen: the active call unless it is minimized.
    public var presented: CallModel? {
        minimized ? nil : screen
    }

    /// The call the green active-call banner returns to: the active call while it is minimized.
    public var banner: CallModel? {
        minimized ? screen : nil
    }

    @ObservationIgnored let coordinator: CallCoordinator
    @ObservationIgnored private let resolvePeer: @Sendable (_ conversationID: String) async throws -> String
    @ObservationIgnored private let describePeer: @Sendable (_ aci: String) -> Peer
    /// The account's own profile name, read per call (internal so the wiring tests can read the production closure).
    @ObservationIgnored let ownProfileName: @Sendable () -> String?
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let videoSurface: CallVideoSurface?
    @ObservationIgnored private var subscription: Task<Void, Never>?
    @ObservationIgnored private var stopped = false

    /// `resolvePeer` maps a conversation to the peer a call may be placed to (throwing when none may be);
    /// `describePeer` an aci to its on-screen name and tint; `videoSurface` draws a video call's tiles (MSGR-8.4-IOS,
    /// the app target's WebRTC renderers; nil draws initials only). MSGR-11.249-IOS: `ownProfileName` is the account's
    /// own profile name (nil without one), read at every call so a name edited in Settings shows on the next call; it
    /// has no default, so a presenter built without the profile read does not compile.
    public init(
        coordinator: CallCoordinator,
        resolvePeer: @escaping @Sendable (String) async throws -> String,
        describePeer: @escaping @Sendable (String) -> Peer,
        ownProfileName: @escaping @Sendable () -> String?,
        videoSurface: CallVideoSurface? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.coordinator = coordinator
        self.resolvePeer = resolvePeer
        self.describePeer = describePeer
        self.ownProfileName = ownProfileName
        self.videoSurface = videoSurface
        self.now = now
    }

    /// Subscribes to the coordinator's events (once). Awaited before any call is placed, so `.outgoing` is never
    /// published before this presenter listens.
    public func start() async {
        guard !stopped, subscription == nil else { return }
        subscription = Task {}
        let events = await coordinator.events()
        guard !stopped else { return }
        subscription = Task { [weak self] in
            for await event in events {
                self?.handle(event)
            }
        }
    }

    /// Places a voice call in `conversationID` (the header's Voice call); the screen appears with its `.outgoing`.
    public func startVoiceCall(conversationID: String) async throws {
        guard !stopped else { throw CallStartFailure.notAllowed }
        await start()
        let peer = try await resolvePeer(conversationID)
        guard !stopped else { throw CallStartFailure.notAllowed }
        try await coordinator.startVoiceCall(peerAci: peer)
    }

    /// Places a video call in `conversationID` (the header's Video call, MSGR-8.4-IOS): the same coordinator, asking
    /// for camera access in context; the screen appears with its `.outgoing`.
    public func startVideoCall(conversationID: String) async throws {
        guard !stopped else { throw CallStartFailure.notAllowed }
        await start()
        let peer = try await resolvePeer(conversationID)
        guard !stopped else { throw CallStartFailure.notAllowed }
        try await coordinator.startVideoCall(peerAci: peer)
    }

    /// Minimize call (MSGR-8.6-IOS): dismisses the full-screen call and shows the banner. The call itself — its
    /// coordinator session, peer connection, tracks, mute and camera state — is untouched. A no-op without a live call.
    public func minimize() {
        guard !stopped, let screen, screen.phase != .ended else { return }
        minimized = true
    }

    /// The banner's tap (MSGR-8.6-IOS): shows the SAME call model full screen again — nothing is placed, accepted or
    /// rebuilt. Once the call ended (a peer's hangup racing the tap) there is nothing to show: `presented` stays nil.
    public func restore() {
        minimized = false
    }

    /// Account teardown closes media before credentials disappear and retires this coordinator permanently.
    public func stop() async {
        stopped = true
        subscription?.cancel()
        subscription = nil
        if Self.current === self {
            Self.current = nil
        }
        CallStack.remove(coordinator: coordinator)
        await coordinator.shutdown()
        screen?.apply(.ended)
        screen = nil
        minimized = false
    }

    deinit { subscription?.cancel() }

    /// Applies one coordinator event to the presentation.
    func handle(_ event: CallEvent) {
        guard !stopped else { return }
        switch event {
        case let .outgoing(session), let .incoming(session):
            present(session)
        case let .phase(callId, phase):
            screen(for: callId)?.apply(.phase(phase))
        case let .transport(callId, transport):
            screen(for: callId)?.apply(.transport(transport))
        case let .muted(callId, muted):
            screen(for: callId)?.apply(.muted(muted))
        case let .ringback(callId, playing):
            screen(for: callId)?.apply(.ringback(playing))
        case let .camera(callId, camera):
            screen(for: callId)?.apply(.camera(camera))
        case let .facing(callId, facing):
            screen(for: callId)?.apply(.facing(facing))
        case let .ended(callId, _):
            dismiss(callId)
        case .missed:
            // Nothing is presented for a missed call; the stack's `CallHistoryRecorder` (MSGR-8.8-IOS) persists it.
            break
        }
    }

    private func screen(for callId: String) -> CallModel? {
        screen?.id == callId ? screen : nil
    }

    private func dismiss(_ callId: String) {
        guard let model = screen(for: callId) else { return }
        model.apply(.ended)
        // MSGR-8.6-IOS: one `.ended` clears BOTH presentations — the full-screen call and the banner.
        screen = nil
        minimized = false
    }

    private func present(_ session: CallSession) {
        let peer = describePeer(session.peerAci)
        minimized = false
        screen = CallModel(
            callId: session.callId,
            peerName: peer.name,
            tintIndex: peer.tintIndex,
            selfInitials: CallPresenter.ownInitials(profileName: ownProfileName()),
            direction: session.direction,
            isVideo: session.video,
            videoSurface: videoSurface,
            controls: CoordinatorCallControls(coordinator: coordinator, callId: session.callId),
            now: now
        )
    }
}

/// Where the call screen's Accept / End go first (MSGR-8.5-IOS): the system call UI, when it shows that call, so
/// CallKit owns the call's audio session and its own UI stays in step; each closure answers false when it does not
/// (no CallKit adapter: `swift test`, a UI-test launch, a call the system refused), and the screen acts on the
/// coordinator directly.
struct SystemCallRouting: Sendable {
    let answer: @MainActor @Sendable (_ callId: String) -> Bool
    let end: @MainActor @Sendable (_ callId: String) -> Bool

    /// The process's CallKit bridge (`CallKitHub`).
    static let callKit = SystemCallRouting(
        answer: { callId in CallKitHub.resolve()?.requestAnswer(callId: callId) ?? false },
        end: { callId in CallKitHub.resolve()?.requestEnd(callId: callId) ?? false }
    )
}

/// The call screen's seam, filled with the coordinator and scoped to one `callId`, so a stale screen can never act on
/// another call. Accept and End go through the system call UI when it shows the call (MSGR-8.5-IOS), which performs
/// them on the same coordinator; mute goes to the coordinator, and the CallKit bridge mirrors it.
struct CoordinatorCallControls: CallSessionControlling {
    let coordinator: CallCoordinator
    let callId: String
    var system: SystemCallRouting = .callKit

    func setMuted(_ muted: Bool) async {
        await coordinator.setMuted(muted, callId: callId)
    }

    func end() async {
        if await system.end(callId) {
            return
        }
        await coordinator.hangup(callId: callId)
    }

    func accept() async {
        if await system.answer(callId) {
            return
        }
        await coordinator.accept(callId: callId)
    }

    func setCameraEnabled(_ enabled: Bool) async {
        await coordinator.setCameraEnabled(enabled, callId: callId)
    }

    func flipCamera() async {
        await coordinator.flipCamera(callId: callId)
    }
}

extension View {
    /// Presents `calls`' active call full screen (a sheet where full-screen covers do not exist) unless it is
    /// minimized (MSGR-8.6-IOS); the call screen's Minimize call goes to `calls.minimize()`.
    func callPresentation(_ calls: CallPresentation?) -> some View {
        modifier(CallPresentationModifier(calls: calls))
    }
}

private struct CallPresentationModifier: ViewModifier {
    let calls: CallPresentation?

    /// `presented`, not `screen`: minimizing dismisses the cover while the call's model stays alive.
    private var binding: Binding<CallModel?> {
        Binding(get: { calls?.presented }, set: { _ in })
    }

    func body(content: Content) -> some View {
        #if os(iOS)
            content.fullScreenCover(item: binding) { model in
                CallScreenView(model: model) { calls?.minimize() }
                    .uiTestInAppBannerProbe()
            }
        #else
            content.sheet(item: binding) { model in
                CallScreenView(model: model) { calls?.minimize() }
                    .uiTestInAppBannerProbe()
            }
        #endif
    }
}

/// MSGR-8.6-IOS: the green active-call banner above the tabs while `calls`' call is minimized; a tap restores it.
struct ActiveCallBannerSlot: View {
    let calls: CallPresentation?

    var body: some View {
        if let calls, let model = calls.banner {
            ActiveCallBanner(model: model) { calls.restore() }
        }
    }
}
