import Foundation
import MsgrAPI
@testable import MsgrAppShell
import MsgrCore
import MsgrProtocol
import MsgrStorage
import XCTest

@MainActor
final class CallShutdownTests: XCTestCase {
    func testAccountTeardownClosesMediaClearsPresentationAndRetiresTheStack() async throws {
        let media = ShutdownMedia()
        let coordinator = CallCoordinator(signaling: ShutdownSignaling(), peers: media, configuration: { video in
            PeerConnectionConfiguration(iceServers: [], iceTransportPolicy: .relay, video: video)
        }, camera: ShutdownCamera(granted: true))
        let key = UUID().uuidString
        let signaling = LazyCallSignaling { throw MsgrStorageError.couldNotOpenDatabase }
        let originalStack = CallStack.shared(key: key) { CallStack(coordinator: coordinator, signaling: signaling) }
        let presentation = CallPresentation(
            coordinator: coordinator, resolvePeer: { _ in UUID().uuidString.lowercased() },
            describePeer: { _ in CallPresentation.Peer(name: "Mara", tintIndex: 0) },
            ownProfileName: { nil }
        )
        CallPresentation.current = presentation
        defer { CallPresentation.current = nil }
        try await presentation.startVoiceCall(conversationID: "mara")
        let active = await coordinator.activeSession
        XCTAssertNotNil(active)
        await presentation.stop()
        XCTAssertNil(presentation.screen)
        XCTAssertNil(CallPresentation.current)
        XCTAssertEqual(media.closeCount, 1)
        let replacement = CallStack.shared(key: key) { CallStack(coordinator: coordinator, signaling: signaling) }
        XCTAssertFalse(originalStack === replacement, "teardown retained the retired registry entry")
        CallStack.remove(coordinator: coordinator)
        let ended = await coordinator.activeSession
        XCTAssertNil(ended)
        do {
            try await presentation.startVoiceCall(conversationID: "mara")
            XCTFail("a stopped presentation reopened media")
        } catch { XCTAssertEqual(error as? CallStartFailure, .notAllowed) }
        if let active {
            presentation.handle(.outgoing(active))
        }
        XCTAssertNil(presentation.screen, "a queued outgoing event reopened the stopped screen")
        await presentation.stop()
        XCTAssertEqual(media.closeCount, 1)
    }

    // MARK: MSGR-8.4-IOS — capturers and renderers are released

    private func videoPresentation(
        media: ShutdownMedia,
        camera: ShutdownCamera = ShutdownCamera(granted: true)
    ) -> (CallCoordinator, CallPresentation) {
        let coordinator = CallCoordinator(signaling: ShutdownSignaling(), peers: media, configuration: { video in
            PeerConnectionConfiguration(iceServers: [], iceTransportPolicy: .relay, video: video)
        }, camera: camera)
        let presentation = CallPresentation(
            coordinator: coordinator, resolvePeer: { _ in UUID().uuidString.lowercased() },
            describePeer: { _ in CallPresentation.Peer(name: "Mara", tintIndex: 0) },
            ownProfileName: { nil }
        )
        return (coordinator, presentation)
    }

    func testEndReleasesTheCaptureAndASecondVideoCallOpensNoDuplicateSession() async throws {
        let media = ShutdownMedia()
        let (coordinator, presentation) = videoPresentation(media: media)

        try await presentation.startVideoCall(conversationID: "mara")
        XCTAssertEqual(media.liveCaptures, 1, "a granted video call did not start its capturer")
        try await waitFor("the video call screen") { presentation.screen != nil }
        let first = try XCTUnwrap(presentation.screen)
        XCTAssertTrue(first.isVideo, "a video call presented a voice screen")
        await first.end()
        XCTAssertEqual(media.liveCaptures, 0, "End left the capture session running")
        XCTAssertEqual(media.closeCount, 1)

        try await presentation.startVideoCall(conversationID: "mara")
        XCTAssertEqual(media.liveCaptures, 1)
        XCTAssertEqual(media.peakCaptures, 1, "the second call overlapped a leftover capture session")
        XCTAssertEqual(media.openedCaptures, 2)

        await presentation.stop()
        XCTAssertEqual(media.liveCaptures, 0, "account teardown left the camera running")
        let active = await coordinator.activeSession
        XCTAssertNil(active)
    }

    func testTurningTheCameraOffReleasesTheCaptureAndADeniedRetryNeverStartsOne() async throws {
        let media = ShutdownMedia()
        let camera = ShutdownCamera(granted: true)
        let (coordinator, presentation) = videoPresentation(media: media, camera: camera)
        try await presentation.startVideoCall(conversationID: "mara")
        let started = await coordinator.activeSession
        let session = try XCTUnwrap(started)
        XCTAssertEqual(media.liveCaptures, 1)

        await coordinator.setCameraEnabled(false, callId: session.callId)
        XCTAssertEqual(media.liveCaptures, 0, "Turn camera off kept the capture session")

        // Access was withdrawn meanwhile: turning the camera back on asks again and starts nothing.
        camera.granted = false
        await coordinator.setCameraEnabled(true, callId: session.callId)
        XCTAssertEqual(media.liveCaptures, 0, "a denied camera was started")
        let state = await coordinator.activeCamera
        XCTAssertEqual(state, .denied)
        await presentation.stop()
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

private struct ShutdownSignaling: CallSignaling {
    func allowsCall(with _: String) async -> Bool {
        true
    }

    func sendCall(_: CallContent, to _: String) async throws(MessageSendFailure) {}
}

/// Camera access as a test sets it (MSGR-8.4-IOS).
private final class ShutdownCamera: CameraAuthorizing, @unchecked Sendable {
    private let lock = NSLock()
    private var answer: Bool

    init(granted: Bool) {
        answer = granted
    }

    var granted: Bool {
        get { lock.withLock { answer } }
        set { lock.withLock { answer = newValue } }
    }

    func requestCameraAccess() async -> Bool {
        granted
    }
}

private final class ShutdownMedia: PeerConnectionFactory, PeerConnecting, @unchecked Sendable {
    private let lock = NSLock()
    private var closes = 0
    private var capturing = false
    private var live = 0
    private var peak = 0
    private var opened = 0
    var closeCount: Int {
        lock.withLock { closes }
    }

    /// Capture sessions alive now / at most at once / ever opened (MSGR-8.4-IOS).
    var liveCaptures: Int {
        lock.withLock { live }
    }

    var peakCaptures: Int {
        lock.withLock { peak }
    }

    var openedCaptures: Int {
        lock.withLock { opened }
    }

    func setVideoEnabled(_ enabled: Bool) async -> Bool {
        setCapturing(enabled)
        return enabled
    }

    func setCameraFacing(_: CameraFacing) async {}

    private func setCapturing(_ on: Bool) {
        lock.withLock {
            guard capturing != on else { return }
            capturing = on
            live += on ? 1 : -1
            if on {
                opened += 1
                peak = max(peak, live)
            }
        }
    }

    func makePeerConnection(
        configuration _: PeerConnectionConfiguration, events _: AsyncStream<PeerConnectionEvent>.Continuation
    ) async throws -> any PeerConnecting {
        self
    }

    func createOffer() async throws -> String {
        "v=0"
    }

    func createAnswer() async throws -> String {
        "v=0"
    }

    func setRemoteDescription(_: String, isOffer _: Bool) async throws {}
    func addCandidate(_: CallContent.Candidate) async throws {}
    func setAudioEnabled(_: Bool) async {}
    func close() async {
        lock.withLock { closes += 1 }
        setCapturing(false)
    }
}
