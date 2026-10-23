import Foundation
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
import XCTest

/// Records the call steps the coordinator sends (MSGR-8.4-IOS); every peer may be called.
private final class VideoSignaling: CallSignaling, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [CallContent] = []

    var sent: [CallContent] {
        lock.withLock { recorded }
    }

    func sendCall(_ call: CallContent, to _: String) async throws(MessageSendFailure) {
        lock.withLock { recorded.append(call) }
    }

    func allowsCall(with _: String) async -> Bool {
        true
    }
}

/// MSGR-8.4-IOS: video in the ONE production coordinator, over a recording fake peer (no WebRTC): camera access asked
/// in context, the video seam driven only for video calls, a denied camera that never reads as active, Flip, and
/// capture sessions released on End with no duplicate on the next call.
final class CallVideoTests: XCTestCase {
    private let peer = "5c1d7c4e-2b7a-4f1e-9a43-3c0b6a1d8e21"

    private func coordinator(
        signaling: VideoSignaling = VideoSignaling(),
        media: FakePeerFactory,
        camera: ScriptedCamera,
        clock: TestClock = TestClock()
    ) -> CallCoordinator {
        CallCoordinator(
            signaling: signaling,
            peers: media,
            configuration: { video in
                PeerConnectionConfiguration(iceServers: [], iceTransportPolicy: .relay, video: video)
            },
            camera: camera,
            clock: PreKeyClock { clock.now }
        )
    }

    private func videoOffer(at milliseconds: Int64) throws -> IncomingCallSignal {
        try IncomingCallSignal(
            sourceAci: peer,
            sourceDeviceId: 1,
            serverTimestamp: milliseconds,
            content: XCTUnwrap(CallContent(
                callId: UUID().uuidString,
                type: .offer,
                sdp: CallFixture.offerSDP,
                video: true
            ))
        )
    }

    /// The video-seam steps `peer` received, in order.
    private static func videoSteps(of peer: FakePeerConnection) -> [FakePeerConnection.Call] {
        peer.calls.filter { call in
            switch call {
            case .setVideoEnabled, .setCameraFacing: true
            default: false
            }
        }
    }

    /// The camera state a `.camera` event carries; nil for any other event.
    private static func camera(in event: CallEvent) -> CallCameraState? {
        switch event {
        case let .camera(_, state):
            state
        default:
            nil
        }
    }

    /// Events up to (and including) the first that satisfies `stop`, bounded per event.
    private static func events(
        _ iterator: inout AsyncStream<CallEvent>.Iterator,
        until what: String,
        _ stop: (CallEvent) -> Bool
    ) async throws -> [CallEvent] {
        var seen: [CallEvent] = []
        while true {
            let event = try await CallFixture.next(&iterator, what)
            seen.append(event)
            if stop(event) {
                return seen
            }
        }
    }

    func testAVideoCallAsksForTheCameraThenOffersVideoWithTheCameraTrackEnabled() async throws {
        let signaling = VideoSignaling()
        let media = FakePeerFactory()
        let camera = ScriptedCamera(true)
        let calls = coordinator(signaling: signaling, media: media, camera: camera)
        var events = await calls.events().makeAsyncIterator()

        let session = try await calls.startVideoCall(peerAci: peer)

        XCTAssertTrue(session.video)
        XCTAssertEqual(camera.asks, 1)
        let connection = try XCTUnwrap(media.peers.first)
        XCTAssertTrue(connection.configuration.video, "the peer connection was not configured for video")
        // MSGR-11.42-IOS: the offer is created (and sent) BEFORE the camera starts, so the cold start of the capture
        // device never delays it.
        XCTAssertEqual(connection.calls, [
            .setAudioEnabled(true), .createOffer, .setCameraFacing(.front), .setVideoEnabled(true),
        ])
        XCTAssertEqual(signaling.sent.map(\.type), [.offer])
        XCTAssertEqual(signaling.sent.first?.video, true, "the offer did not carry video=true")
        let seen = try await Self.events(&events, until: "the camera on") { $0 == .camera(callId: session.callId, .on) }
        XCTAssertEqual(seen.first, .outgoing(session))
        let active = await calls.activeCamera
        XCTAssertEqual(active, .on)
    }

    func testAVoiceCallNeverAsksForTheCameraOrTouchesTheVideoSeam() async throws {
        let media = FakePeerFactory()
        let camera = ScriptedCamera(true)
        let calls = coordinator(media: media, camera: camera)

        let session = try await calls.startVoiceCall(peerAci: peer)
        await calls.setCameraEnabled(true, callId: session.callId)
        await calls.flipCamera(callId: session.callId)

        XCTAssertFalse(session.video)
        XCTAssertEqual(camera.asks, 0)
        let connection = try XCTUnwrap(media.peers.first)
        XCTAssertFalse(connection.configuration.video)
        XCTAssertEqual(Self.videoSteps(of: connection), [])
        XCTAssertEqual(media.captures.openedSessions, 0)
    }

    /// AC3: the permission boundary. Denied access still places the call (audio usable, mute works), the video track
    /// is never enabled, `.camera(.on)` is never published, and turning the camera on asks again but stays denied.
    func testADeniedCameraKeepsTheAudioCallAndNeverReportsAnActiveCamera() async throws {
        let signaling = VideoSignaling()
        let media = FakePeerFactory()
        let camera = ScriptedCamera(false)
        let calls = coordinator(signaling: signaling, media: media, camera: camera)
        var events = await calls.events().makeAsyncIterator()

        let session = try await calls.startVideoCall(peerAci: peer)
        let seen = try await Self.events(&events, until: "the denied camera") { Self.camera(in: $0) != nil }
        XCTAssertEqual(seen.last, .camera(callId: session.callId, .denied))
        XCTAssertEqual(signaling.sent.map(\.type), [.offer], "a denied camera stopped the call")

        await calls.setMuted(true, callId: session.callId)
        await calls.setCameraEnabled(true, callId: session.callId)
        await calls.setMuted(false, callId: session.callId)
        let unmuted = try await Self.events(&events, until: "unmuted") { $0 == .muted(callId: session.callId, false) }

        let connection = try XCTUnwrap(media.peers.first)
        XCTAssertFalse(connection.calls.contains(.setVideoEnabled(true)), "a denied camera's track was enabled")
        XCTAssertEqual(connection.calls.filter { $0 == .setAudioEnabled(false) || $0 == .setAudioEnabled(true) }, [
            .setAudioEnabled(true), .setAudioEnabled(false), .setAudioEnabled(true),
        ])
        XCTAssertFalse((seen + unmuted).contains(.camera(callId: session.callId, .on)), "denied read as active")
        XCTAssertEqual(camera.asks, 2, "turning the camera on did not ask again")
        XCTAssertEqual(media.captures.openedSessions, 0)
        let state = await calls.activeCamera
        XCTAssertEqual(state, .denied)
    }

    func testTurningTheCameraOffAndOnAndFlippingReachTheTrackAndTheCaptureDevice() async throws {
        let media = FakePeerFactory()
        let calls = coordinator(media: media, camera: ScriptedCamera(true))
        var events = await calls.events().makeAsyncIterator()
        let session = try await calls.startVideoCall(peerAci: peer)
        let connection = try XCTUnwrap(media.peers.first)

        await calls.setCameraEnabled(false, callId: session.callId)
        XCTAssertFalse(connection.isCapturing, "Turn camera off kept the capture session")
        await calls.setCameraEnabled(true, callId: session.callId)
        await calls.flipCamera(callId: session.callId)

        XCTAssertEqual(Self.videoSteps(of: connection), [
            .setCameraFacing(.front), .setVideoEnabled(true),
            .setVideoEnabled(false), .setVideoEnabled(true), .setCameraFacing(.back),
        ])
        let seen = try await Self.events(&events, until: "the back camera") {
            $0 == .facing(callId: session.callId, .back)
        }
        let cameras = seen.compactMap(Self.camera(in:))
        XCTAssertEqual(cameras, [.on, .off, .on])
        XCTAssertTrue(connection.isCapturing)
    }

    func testAcceptingAVideoOfferAsksForTheCameraAndAnswersWithVideo() async throws {
        let clock = TestClock()
        let signaling = VideoSignaling()
        let media = FakePeerFactory()
        let camera = ScriptedCamera(true)
        let calls = coordinator(signaling: signaling, media: media, camera: camera, clock: clock)
        let offer = try videoOffer(at: clock.milliseconds)

        await calls.receive(offer)
        XCTAssertEqual(camera.asks, 0, "a ringing call asked for the camera")
        let ringing = await calls.activeSession
        XCTAssertEqual(ringing?.video, true)
        await calls.accept(callId: offer.content.callId)

        XCTAssertEqual(camera.asks, 1)
        let connection = try XCTUnwrap(media.peers.first)
        XCTAssertTrue(connection.configuration.video)
        XCTAssertTrue(connection.calls.contains(.setVideoEnabled(true)))
        XCTAssertEqual(signaling.sent.map(\.type), [.answer])
        XCTAssertEqual(signaling.sent.first?.video, true)
    }

    /// MSGR-11.42-IOS: access granted, but the capture never started (no camera at the selected position, no usable
    /// format). The camera reads `.off` — never `.on` — and turning it on again retries the start.
    func testACaptureThatNeverStartedNeverReportsTheCameraOnAndTurningItOnRetries() async throws {
        let media = FakePeerFactory(videoStartSucceeds: false)
        let calls = coordinator(media: media, camera: ScriptedCamera(true))
        var events = await calls.events().makeAsyncIterator()

        let session = try await calls.startVideoCall(peerAci: peer)
        let connection = try XCTUnwrap(media.peers.first)
        XCTAssertTrue(connection.calls.contains(.setVideoEnabled(true)), "a granted camera was never started")
        XCTAssertFalse(connection.isCapturing)
        let failed = await calls.activeCamera
        XCTAssertEqual(failed, .off, "a capture that never started read as an active camera")

        connection.videoStartSucceeds = true
        await calls.setCameraEnabled(true, callId: session.callId)
        let retried = await calls.activeCamera
        XCTAssertEqual(retried, .on, "turning the camera on did not retry the failed start")
        XCTAssertTrue(connection.isCapturing)
        XCTAssertEqual(Self.videoSteps(of: connection), [
            .setCameraFacing(.front), .setVideoEnabled(true), .setVideoEnabled(true),
        ])

        let seen = try await Self.events(&events, until: "the retried camera on") {
            $0 == .camera(callId: session.callId, .on)
        }
        XCTAssertEqual(seen.compactMap(Self.camera(in:)), [.on], "the failed start published a camera state")
    }

    /// A stale video offer is missed before anything could start a camera: no peer, no ask, no capture session.
    func testAStaleVideoOfferStartsNoCapture() async throws {
        let clock = TestClock()
        let media = FakePeerFactory()
        let camera = ScriptedCamera(true)
        let calls = coordinator(media: media, camera: camera, clock: clock)
        var events = await calls.events().makeAsyncIterator()
        let stale = try videoOffer(at: clock.milliseconds - 61000)

        await calls.receive(stale)

        let missed = try await CallFixture.next(&events, "the missed video call")
        XCTAssertEqual(
            missed,
            .missed(callId: stale.content.callId, peerAci: peer, video: true, offeredAt: stale.serverTimestamp),
            "a missed video call must say it was video (MSGR-8.8-IOS call history)"
        )
        XCTAssertTrue(media.peers.isEmpty)
        XCTAssertEqual(camera.asks, 0)
        XCTAssertEqual(media.captures.openedSessions, 0)
    }

    /// AC2: End releases the capture session (create-then-release), and a second call opens no duplicate.
    func testEndReleasesTheCaptureAndASecondCallOpensNoDuplicateSession() async throws {
        let media = FakePeerFactory()
        let calls = coordinator(media: media, camera: ScriptedCamera(true))

        let first = try await calls.startVideoCall(peerAci: peer)
        XCTAssertEqual(media.captures.liveSessions, 1)
        await calls.hangup(callId: first.callId)
        XCTAssertEqual(media.captures.liveSessions, 0, "End left the capture session running")
        XCTAssertEqual(media.peers.first?.calls.last, .close)

        let second = try await calls.startVideoCall(peerAci: peer)
        XCTAssertEqual(media.captures.liveSessions, 1)
        XCTAssertEqual(media.captures.peakSessions, 1, "two capture sessions were alive at once")
        XCTAssertEqual(media.captures.openedSessions, 2)
        await calls.hangup(callId: second.callId)
        XCTAssertEqual(media.captures.liveSessions, 0)
    }
}
