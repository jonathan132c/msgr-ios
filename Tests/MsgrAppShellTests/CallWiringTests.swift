import Foundation
import MsgrAPI
@testable import MsgrAppShell
import MsgrCallFeature
import MsgrCore
@testable import MsgrProtocol
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// Sends nothing; every peer may be called.
struct SilentSignaling: CallSignaling {
    func sendCall(_: CallContent, to _: String) async throws(MessageSendFailure) {}

    func allowsCall(with _: String) async -> Bool {
        true
    }
}

/// Camera access always granted (MSGR-8.4-IOS).
struct GrantedCamera: CameraAuthorizing {
    func requestCameraAccess() async -> Bool {
        true
    }
}

/// A peer connection that does nothing and reports only what the test scripts.
final class ScriptablePeers: PeerConnectionFactory, @unchecked Sendable {
    private let lock = NSLock()
    private var streams: [AsyncStream<PeerConnectionEvent>.Continuation] = []
    let peer = InertPeer()

    func emit(_ event: PeerConnectionEvent) {
        lock.withLock { streams.last }?.yield(event)
    }

    func makePeerConnection(
        configuration _: PeerConnectionConfiguration,
        events: AsyncStream<PeerConnectionEvent>.Continuation
    ) async throws -> any PeerConnecting {
        lock.withLock { streams.append(events) }
        return peer
    }
}

final class InertPeer: PeerConnecting, @unchecked Sendable {
    private let lock = NSLock()
    private var audio: [Bool] = []
    private var video: [Bool] = []
    private var facings: [CameraFacing] = []
    private var closes = 0

    var audioEnabled: [Bool] {
        lock.withLock { audio }
    }

    /// MSGR-8.4-IOS: every video track enable / disable and every capture camera, in order.
    var videoEnabled: [Bool] {
        lock.withLock { video }
    }

    var cameraFacings: [CameraFacing] {
        lock.withLock { facings }
    }

    func setVideoEnabled(_ enabled: Bool) async -> Bool {
        lock.withLock { video.append(enabled) }
        return enabled
    }

    func setCameraFacing(_ facing: CameraFacing) async {
        lock.withLock { facings.append(facing) }
    }

    var closeCount: Int {
        lock.withLock { closes }
    }

    func createOffer() async throws -> String {
        "v=0"
    }

    func createAnswer() async throws -> String {
        "v=0"
    }

    func setRemoteDescription(_: String, isOffer _: Bool) async throws {}
    func addCandidate(_: CallContent.Candidate) async throws {}
    func setAudioEnabled(_ enabled: Bool) async {
        lock.withLock { audio.append(enabled) }
    }

    func close() async {
        lock.withLock { closes += 1 }
    }
}

/// MSGR-8.3-IOS: the shell's call wiring, pinned on the SIGNAL — Always relay calls is read from the persisted
/// preferences when a call builds its peer connection, live delivery hands call steps to the same coordinator the
/// call screen drives, and that coordinator's events reach the presented screen. MSGR-8.4-IOS: Video call goes through
/// the same presentation and coordinator, and the screen's camera / Flip controls reach the media peer.
@MainActor
final class CallWiringTests: XCTestCase {
    private let turnJSON = #"{"username":"1800003600:a","password":"c2VjcmV0","ttl":3600,"#
        + #""uris":["turn:turn.example:3478?transport=udp","turns:turn.example:5349?transport=tcp"]}"#

    func testAlwaysRelayCallsIsReadFromTheStoredPreferencesForEveryCall() async throws {
        let fixture = try ShellFixture()
        defer { fixture.remove() }
        fixture.server.on("GET /v1/calling/turn", .json(200, turnJSON))
        let cache = PrivacyPreferencesCache(database: fixture.launch)
        let source = AppEnvironment.callConfiguration(
            turn: TurnCredentialCache(client: fixture.server.client),
            preferences: cache
        )
        var preferences = PrivacyPreferences.defaults

        preferences.alwaysRelayCalls = true
        try cache.save(preferences)
        let relayed = try await source(false)
        preferences.alwaysRelayCalls = false
        try cache.save(preferences)
        let open = try await source(false)

        XCTAssertEqual(relayed.iceTransportPolicy, .relay)
        XCTAssertEqual(open.iceTransportPolicy, .all)
        XCTAssertEqual(relayed.iceServers.flatMap(\.uris), [
            "turn:turn.example:3478?transport=udp", "turns:turn.example:5349?transport=tcp",
        ])
    }

    func testAnUnreadablePreferenceFailsClosedToRelayOnly() async throws {
        let fixture = try ShellFixture()
        defer { fixture.remove() }
        fixture.server.on("GET /v1/calling/turn", .json(200, turnJSON))
        let unreadable = PrivacyPreferencesCache(
            database: LaunchDatabase { () throws(MsgrStorageError) -> MsgrDatabase in
                throw MsgrStorageError.couldNotOpenDatabase
            }
        )
        let source = AppEnvironment.callConfiguration(
            turn: TurnCredentialCache(client: fixture.server.client),
            preferences: unreadable
        )

        let configuration = try await source(false)

        XCTAssertEqual(configuration.iceTransportPolicy, .relay)
    }

    func testLiveDeliveryHandsCallStepsToTheCoordinatorTheCallScreenDrives() async throws {
        let fixture = try ShellFixture()
        defer { fixture.remove() }
        let environment = AppEnvironment(
            baseURL: fixture.server.client.baseURL,
            keychain: fixture.keychain,
            database: fixture.launch,
            preferences: PrivacyPreferencesCache(database: fixture.launch),
            profiles: ProfileHub(database: fixture.launch, baseURL: fixture.server.client.baseURL),
            attachmentStore: EncryptedAttachmentStore(root: fixture.directory.appendingPathComponent("attachments")),
            attachmentTransport: URLSessionAttachmentTransport()
        )
        let hooks = DeliveryModel.Hooks(
            afterDrain: {},
            onNewText: { _ in },
            onReplaced: {},
            onAttachmentAcked: {}
        )

        let parts = try environment.makeDeliveryParts(
            hooks: hooks,
            client: fixture.server.client,
            credential: fixture.credential
        )
        let handler = await parts.coordinator.processor.callHandler
        let presentation = environment.makeCalls(credential: fixture.credential)
        defer { CallPresentation.current = nil }

        let delivered = try XCTUnwrap(handler as? CallCoordinator, "live delivery drops call steps")
        XCTAssertTrue(delivered === presentation.coordinator, "delivery and the call screen use different coordinators")
        XCTAssertTrue(delivered === environment.callStack(credential: fixture.credential).coordinator)
        let ringback = await delivered.ringback
        XCTAssertTrue(ringback is InstalledCallRingback, "production bypasses the installed media player")
        XCTAssertTrue(CallPresentation.current === presentation)
    }

    func testThePresentationShowsTheCallAndFollowsItsEventsUntilItEnds() async throws {
        let peers = ScriptablePeers()
        let (coordinator, presentation) = makePresentation(peers: peers)
        addTeardownBlock { await presentation.stop() }

        try await presentation.startVoiceCall(conversationID: "mara-okafor")
        try await waitFor("the call screen") { presentation.screen != nil }
        let screen = try XCTUnwrap(presentation.screen)
        XCTAssertEqual(screen.peerName, "Mara Okafor")
        XCTAssertEqual(screen.direction, .outgoing)
        XCTAssertEqual(peers.peer.audioEnabled, [true])

        peers.emit(.selectedCandidatePair(localType: "host", remoteType: "srflx"))
        peers.emit(.state(.connected))
        try await waitFor("connected and direct") { screen.phase == .connected && screen.transport == .direct }
        XCTAssertEqual(screen.statusText, "Encrypted · direct")

        await screen.toggleMute()
        try await waitFor("muted") { screen.isMuted }
        XCTAssertEqual(peers.peer.audioEnabled, [true, false], "the screen did not mute its media peer")
        await screen.toggleMute()
        XCTAssertEqual(peers.peer.audioEnabled, [true, false, true], "the screen did not unmute its media peer")
        await screen.end()
        try await waitFor("the screen dismissed") { presentation.screen == nil }
        XCTAssertEqual(peers.peer.closeCount, 1)
        let active = await coordinator.activeSession
        XCTAssertNil(active)
    }

    /// MSGR-8.4-IOS: Video call reaches the SAME coordinator, the presented screen is a video screen, and its camera
    /// and Flip controls reach the media peer — the screen reads "on" only after the peer's track was enabled.
    func testAVideoCallsScreenDrivesTheCameraAndFlipOfItsMediaPeer() async throws {
        let peers = ScriptablePeers()
        let (coordinator, presentation) = makePresentation(peers: peers)
        addTeardownBlock { await presentation.stop() }

        try await presentation.startVideoCall(conversationID: "mara-okafor")
        try await waitFor("the video call screen") { presentation.screen != nil }
        let screen = try XCTUnwrap(presentation.screen)
        XCTAssertTrue(screen.isVideo, "Video call presented a voice screen")
        let session = await coordinator.activeSession
        XCTAssertEqual(session?.video, true, "Video call placed a voice call")
        try await waitFor("the camera on") { screen.camera == .on }
        XCTAssertEqual(peers.peer.videoEnabled, [true])
        XCTAssertEqual(peers.peer.cameraFacings, [.front])

        await screen.toggleCamera()
        try await waitFor("the camera off") { screen.camera == .off }
        XCTAssertEqual(peers.peer.videoEnabled, [true, false], "Turn camera off did not reach the video track")
        await screen.toggleCamera()
        try await waitFor("the camera back on") { screen.camera == .on }
        XCTAssertEqual(peers.peer.videoEnabled, [true, false, true])

        await screen.flipCamera()
        try await waitFor("the back camera") { screen.facing == .back }
        XCTAssertEqual(peers.peer.cameraFacings, [.front, .back], "Flip camera did not change the capture device")

        await screen.end()
        try await waitFor("the screen dismissed") { presentation.screen == nil }
        XCTAssertEqual(peers.peer.closeCount, 1)
    }

    func testRingbackStopsBeforeDismissalForDeclineBusyRemoteTimeoutAndCallerHangup() async throws {
        for video in [false, true] {
            for exit in ["decline", "busy", "remote-timeout", "caller"] {
                let gate = CallTestGate()
                let player = RecordingCallRingback(stopGate: gate)
                let (coordinator, presentation) = makePresentation(peers: ScriptablePeers(), ringback: player)
                addTeardownBlock {
                    gate.release()
                    await presentation.stop()
                }
                if video {
                    try await presentation.startVideoCall(conversationID: "mara")
                } else {
                    try await presentation.startVoiceCall(conversationID: "mara")
                }
                await fulfillment(of: [player.started], timeout: 5)
                try await waitFor("actual ringback in the screen") { presentation.screen?.isRingbackPlaying == true }
                let model = try XCTUnwrap(presentation.screen)
                presentation.minimize()
                XCTAssertTrue(presentation.banner === model)
                presentation.restore()
                XCTAssertTrue(presentation.presented === model)
                XCTAssertEqual(player.startCount, 1, "restore started another tone")
                presentation.minimize()
                let signal = try CallKitFixture.step(
                    exit == "busy" ? .busy : .hangup, callId: model.id,
                    reason: exit == "remote-timeout" ? "timeout" : nil, clock: TestClock()
                )
                let ending = Task {
                    if exit == "caller" {
                        await coordinator.hangup(callId: model.id)
                    } else {
                        await coordinator.receive(signal)
                    }
                }
                await fulfillment(of: [player.stopping], timeout: 5)
                XCTAssertEqual(player.live, [model.id])
                XCTAssertTrue(presentation.banner === model, "dismissed before native stop completed")
                gate.release()
                await ending.value
                try await waitFor("screen and banner dismissed after stop") { presentation.screen == nil }
                XCTAssertNil(presentation.banner)
                XCTAssertNil(presentation.presented)
                XCTAssertFalse(presentation.minimized)
                XCTAssertFalse(model.isRingbackPlaying)
                XCTAssertTrue(player.live.isEmpty)
                await presentation.stop()
            }
        }
    }

    func testAccountShutdownStopsRingbackBeforeRemovingTheScreen() async throws {
        let gate = CallTestGate()
        let player = RecordingCallRingback(stopGate: gate)
        let (_, presentation) = makePresentation(peers: ScriptablePeers(), ringback: player)
        addTeardownBlock {
            gate.release()
            await presentation.stop()
        }
        try await presentation.startVoiceCall(conversationID: "mara")
        await fulfillment(of: [player.started], timeout: 5)
        try await waitFor("ringback before shutdown") { presentation.screen?.isRingbackPlaying == true }
        let model = try XCTUnwrap(presentation.screen)
        let shutdown = Task { await presentation.stop() }
        await fulfillment(of: [player.stopping], timeout: 5)
        XCTAssertTrue(presentation.screen === model)
        gate.release()
        await shutdown.value
        XCTAssertNil(presentation.screen)
        XCTAssertFalse(model.isRingbackPlaying)
        XCTAssertTrue(player.live.isEmpty)
    }

    func testInstalledRingbackResolvesMediaAtUseTime() async {
        let slot = LateRingbackSlot()
        let installed = InstalledCallRingback(resolve: { slot.resolve() })
        let player = RecordingCallRingback()
        slot.install(player)
        let (_, playback) = AsyncStream<Bool>.makeStream()
        await installed.start(callId: "installed", video: true, playback: playback)
        await fulfillment(of: [player.started], timeout: 5)
        XCTAssertEqual(player.live, ["installed"])
        await installed.stop(callId: "installed")
        XCTAssertTrue(player.live.isEmpty)
    }

    private func makePresentation(
        peers: ScriptablePeers, ringback: any CallRingbackPlaying = UnavailableCallRingback()
    ) -> (CallCoordinator, CallPresentation) {
        let coordinator = CallCoordinator(
            signaling: SilentSignaling(),
            peers: peers,
            configuration: { video in
                PeerConnectionConfiguration(iceServers: [], iceTransportPolicy: .relay, video: video)
            },
            camera: GrantedCamera(),
            ringback: ringback
        )
        let presentation = CallPresentation(
            coordinator: coordinator,
            resolvePeer: { _ in "5c1d7c4e-2b7a-4f1e-9a43-3c0b6a1d8e21" },
            describePeer: { _ in CallPresentation.Peer(name: "Mara Okafor", tintIndex: 3) },
            ownProfileName: { nil }
        )

        return (coordinator, presentation)
    }

    /// Waits for `condition`, bounded at 5 s, on the presentation's own state (never a fixed sleep before asserting).
    private func waitFor(_ what: String, _ condition: @MainActor () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(5)
        while !condition() {
            guard Date() < deadline else {
                return XCTFail("timed out waiting for \(what)")
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

private final class LateRingbackSlot: @unchecked Sendable {
    private let lock = NSLock()
    private var installed: (any CallRingbackPlaying)?

    func resolve() -> any CallRingbackPlaying {
        lock.withLock { installed ?? UnavailableCallRingback() }
    }

    func install(_ player: any CallRingbackPlaying) {
        lock.withLock { installed = player }
    }
}
