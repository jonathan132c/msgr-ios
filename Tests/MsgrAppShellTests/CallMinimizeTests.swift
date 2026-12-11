import Foundation
import LibSignalClient
import MsgrAPI
@testable import MsgrAppShell
import MsgrCallFeature
import MsgrCore
@testable import MsgrProtocol
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-8.6-IOS: Minimize call and the green banner, pinned on the SIGNAL. Voice and video calls are placed through
/// the shell's ONE `CallPresentation` over Bob's PRODUCTION call stack (`VoIPPushFixture`: the one `CallCoordinator`,
/// its `CallHistoryRecorder` writing the encrypted store, live delivery's `EnvelopeProcessor` handing it Alice's REAL
/// sealed `call` steps). Minimizing and returning keep the SAME `CallModel` — the same session, tracks, mute, camera
/// and duration — and the coordinator's media factory is asked for exactly ONE peer connection per call; the peer's
/// hangup (delivered through `GET /messages`) or a local End clears the call screen AND the banner in one `.ended`, and
/// the Calls tab gets exactly one completed row for that callId. Every wait is on the effect itself, bounded.
@MainActor
final class CallMinimizeTests: XCTestCase {
    private let aliceName = "alice.42"

    // MARK: AC1 / AC2 — minimize and return keep the one session

    func testMinimizeAndReturnKeepTheSameVoiceSessionAndItsMuteWithOnePeerConnection() async throws {
        let (fixture, presentation) = try await makeCall()
        defer { fixture.bob.remove() }
        try await presentation.startVoiceCall(conversationID: conversationID(fixture))
        let screen = try await connectedScreen(fixture, presentation)
        await screen.toggleMute()
        let connectedAt = screen.connectedAt
        let session = await fixture.coordinator.activeSession

        presentation.minimize()
        XCTAssertTrue(presentation.minimized)
        XCTAssertNil(presentation.presented, "Minimize left the call screen up")
        XCTAssertTrue(presentation.banner === screen, "the banner is not the call that was minimized")
        XCTAssertEqual(presentation.banner?.peerName, aliceName, "the banner does not show the trusted name")

        presentation.restore()
        XCTAssertFalse(presentation.minimized)
        XCTAssertNil(presentation.banner)
        XCTAssertTrue(presentation.presented === screen, "returning rebuilt the call screen")
        XCTAssertTrue(screen.isMuted, "returning lost the call's mute")
        XCTAssertEqual(screen.phase, .connected)
        XCTAssertEqual(screen.connectedAt, connectedAt, "returning restarted the call's duration")
        let returned = await fixture.coordinator.activeSession
        XCTAssertEqual(returned, session, "returning changed the active session")
        XCTAssertEqual(fixture.peers.connections, 1, "minimize / return created another peer connection")

        await presentation.stop()
    }

    func testMinimizeAndReturnKeepTheSameVideoSessionAndItsLiveCamera() async throws {
        let (fixture, presentation) = try await makeCall()
        defer { fixture.bob.remove() }
        try await presentation.startVideoCall(conversationID: conversationID(fixture))
        let screen = try await connectedScreen(fixture, presentation)
        try await waitFor("the camera on") { screen.camera == .on }
        XCTAssertTrue(screen.isVideo)

        presentation.minimize()
        XCTAssertTrue(presentation.banner === screen)
        XCTAssertTrue(presentation.banner?.isVideo == true)
        presentation.restore()

        XCTAssertTrue(presentation.presented === screen, "returning rebuilt the video call screen")
        XCTAssertEqual(screen.camera, .on, "returning turned the outgoing video off")
        XCTAssertTrue(screen.showsLocalVideo)
        let session = await fixture.coordinator.activeSession
        XCTAssertEqual(session?.video, true)
        XCTAssertEqual(fixture.peers.connections, 1, "minimize / return created another peer connection")

        await presentation.stop()
    }

    // MARK: AC2 / AC3 — the peer's hangup while minimized

    func testThePeersHangupWhileMinimizedClearsBothPresentationsAndRecordsOneCompletedCall() async throws {
        for video in [false, true] {
            let (fixture, presentation) = try await makeCall()
            defer { fixture.bob.remove() }
            let id = try conversationID(fixture)
            if video {
                try await presentation.startVideoCall(conversationID: id)
            } else {
                try await presentation.startVoiceCall(conversationID: id)
            }
            let screen = try await connectedScreen(fixture, presentation)
            let callId = screen.id
            presentation.minimize()
            XCTAssertNotNil(presentation.banner)

            // Alice hangs up: her sealed `hangup` reaches Bob's coordinator through his production pull.
            let hangup = try XCTUnwrap(CallContent(callId: callId, type: .hangup, video: video))
            try await deliver(fixture, [fixture.sealed(hangup)])
            try await waitFor("both presentations cleared") { presentation.screen == nil }

            XCTAssertNil(presentation.banner, "the peer's hangup left the banner up (video: \(video))")
            XCTAssertNil(presentation.presented, "the peer's hangup re-presented the call (video: \(video))")
            XCTAssertFalse(presentation.minimized)
            XCTAssertEqual(screen.phase, .ended)
            try await assertOneCompletedRow(fixture, callId: callId, video: video)
            XCTAssertEqual(fixture.peers.connections, 1, "a duplicate peer connection (video: \(video))")

            // Returning after the call ended shows nothing and builds nothing.
            presentation.restore()
            XCTAssertNil(presentation.presented)
            XCTAssertEqual(fixture.peers.connections, 1)
            await presentation.stop()
        }
    }

    // MARK: AC1 / AC3 — a local End after returning

    func testEndingAfterReturningClearsTheBannerAndRecordsOneCompletedCall() async throws {
        let (fixture, presentation) = try await makeCall()
        defer { fixture.bob.remove() }
        try await presentation.startVoiceCall(conversationID: conversationID(fixture))
        let screen = try await connectedScreen(fixture, presentation)
        presentation.minimize()
        presentation.restore()
        presentation.minimize()
        presentation.restore()

        await screen.end()
        try await waitFor("the call ended") { presentation.screen == nil }

        XCTAssertNil(presentation.banner)
        XCTAssertFalse(presentation.minimized)
        try await assertOneCompletedRow(fixture, callId: screen.id, video: false)
        XCTAssertEqual(fixture.peers.connections, 1)
        await presentation.stop()
    }

    // MARK: Guards

    /// A minimized call's banner never outlives the account (teardown), and nothing minimizes without a call.
    func testStopClearsTheBannerAndMinimizeNeedsALiveCall() async throws {
        let (fixture, presentation) = try await makeCall()
        defer { fixture.bob.remove() }
        presentation.minimize()
        XCTAssertFalse(presentation.minimized, "minimized with no call")

        try await presentation.startVoiceCall(conversationID: conversationID(fixture))
        _ = try await connectedScreen(fixture, presentation)
        presentation.minimize()
        XCTAssertNotNil(presentation.banner)

        await presentation.stop()
        XCTAssertNil(presentation.banner, "account teardown left the banner up")
        XCTAssertFalse(presentation.minimized)
        XCTAssertNil(presentation.screen)
    }

    /// A new call's screen is presented, never born minimized behind a stale banner flag.
    func testANewCallIsPresentedFullScreen() async throws {
        let (fixture, presentation) = try await makeCall()
        defer { fixture.bob.remove() }
        try await presentation.startVoiceCall(conversationID: conversationID(fixture))
        let first = try await connectedScreen(fixture, presentation)
        presentation.minimize()
        // `.outgoing` for another call can only follow an `.ended`; replay the pair the coordinator publishes.
        presentation.handle(.ended(callId: first.id, .hangup))
        presentation.handle(.outgoing(CallSession(
            callId: UUID().uuidString.lowercased(),
            peerAci: fixture.aliceAci,
            direction: .outgoing,
            video: false
        )))

        XCTAssertFalse(presentation.minimized)
        XCTAssertNotNil(presentation.presented)
        XCTAssertFalse(presentation.presented === first)
        await presentation.stop()
    }

    // MARK: AC3 — captured logs

    /// A minimized call returned to and hung up by the peer logs no SDP, ICE or key material on stdout, stderr or
    /// the unified log (`ProcessLogCapture` proves it can see first). Key material is the call's own: Bob's Keychain
    /// secrets (the SQLCipher key, his identity key pair), Alice's identity key as Bob trusts it and the Signal
    /// session record that sealed every step — each in every form a log line could spell it.
    func testAMinimizedCallLogsNoSDPICEOrKeyMaterial() async throws {
        let (fixture, presentation) = try await makeCall()
        defer { fixture.bob.remove() }
        let id = try conversationID(fixture)
        let keysBefore = try keyMaterial(fixture)
        let capture = try ProcessLogCapture()
        try await presentation.startVideoCall(conversationID: id)
        let screen = try await connectedScreen(fixture, presentation)
        let candidate = "candidate:842163049 1 udp 1677729535 203.0.113.7 49152 typ srflx raddr 0.0.0.0"
        fixture.peers.emit(.localCandidate(CallContent.Candidate(candidate: candidate, sdpMLineIndex: 0, sdpMid: "0")))
        presentation.minimize()
        presentation.restore()
        presentation.minimize()
        let hangup = try XCTUnwrap(CallContent(callId: screen.id, type: .hangup, video: true))
        try await deliver(fixture, [fixture.sealed(hangup)])
        try await waitFor("the call ended") { presentation.screen == nil }
        try await assertOneCompletedRow(fixture, callId: screen.id, video: true)
        let captured = try await capture.finish()
        // The session ratcheted during the call: its record before AND after are both key material.
        let keys = try keysBefore + keyMaterial(fixture)
        XCTAssertGreaterThanOrEqual(keys.count, 8, "the key material under test is incomplete")

        for marker in ["v=0\r\n", "a=fingerprint", "candidate:", "203.0.113.7"] {
            XCTAssertFalse(captured.all.contains(marker), "a captured log carries SDP / ICE (\(marker))")
        }
        for marker in keys {
            XCTAssertFalse(
                captured.all.contains(marker),
                "a captured log carries key material (\(marker.prefix(12))…)"
            )
        }
        await presentation.stop()
    }

    /// Bob's Keychain secrets, Alice's identity key and Bob's session with her, as base64 and lowercase hex.
    private func keyMaterial(_ fixture: VoIPPushFixture) throws -> [String] {
        let secrets = try [KeychainItem.dbKey, .identityKeyPair].map { item in
            try XCTUnwrap(try fixture.bob.keychain.get(item), "no \(item.rawValue) in the fixture keychain")
        }
        let store = MsgrSignalProtocolStore(database: fixture.bob.database, keychain: fixture.bob.keychain)
        let alice = try ProtocolAddress(name: fixture.aliceAci, deviceId: 1)
        let identity = try XCTUnwrap(
            try store.identity(for: alice, context: NullContext()),
            "Bob holds no identity key for Alice"
        )
        let session = try XCTUnwrap(
            try store.loadSession(for: alice, context: NullContext()),
            "Bob holds no session with Alice"
        )
        let material = secrets + [Data(identity.serialize()), Data(session.serialize())]
        return material.flatMap { data in
            [data.base64EncodedString(), data.map { String(format: "%02x", $0) }.joined()]
        }
    }

    // MARK: Helpers

    /// Bob's production stack with Alice's trusted name and a Signal session to her (her stale offer — one missed
    /// row, no media), and the shell's presentation over that ONE coordinator, named as the shell names peers.
    private func makeCall() async throws -> (VoIPPushFixture, CallPresentation) {
        let fixture = try await VoIPPushFixture()
        let username = try XCTUnwrap(Username(aliceName))
        try PeerProfileStore(database: fixture.bob.database).rememberUsername(aci: fixture.aliceAci, username: username)
        let (staleId, stale) = try await fixture.sealedOffer(age: 61)
        try await deliver(fixture, [stale])
        try await waitFor("the session-setting missed call") {
            try fixture.messages.callHistory().contains { $0.id == staleId }
        }
        let aliceAci = fixture.aliceAci
        let signaling = fixture.signaling
        let presentation = CallPresentation(
            coordinator: fixture.coordinator,
            resolvePeer: { _ in aliceAci },
            describePeer: { aci in signaling.describe(aci: aci) },
            ownProfileName: { nil }
        )
        XCTAssertEqual(fixture.peers.connections, 0, "a stale offer built a peer connection")
        return (fixture, presentation)
    }

    private func conversationID(_ fixture: VoIPPushFixture) throws -> String {
        try XCTUnwrap(try fixture.messages.directConversationSummary(aci: fixture.aliceAci)).id
    }

    /// The presented call once its media connected (scripted through the coordinator's peer events).
    private func connectedScreen(
        _ fixture: VoIPPushFixture,
        _ presentation: CallPresentation
    ) async throws -> CallModel {
        try await waitFor("the call screen") { presentation.presented != nil }
        let screen = try XCTUnwrap(presentation.presented)
        fixture.peers.emit(.selectedCandidatePair(localType: "relay", remoteType: "relay"))
        fixture.peers.emit(.state(.connected))
        try await waitFor("connected") { screen.phase == .connected }
        return screen
    }

    /// Exactly one Calls-tab row for `callId`, completed — never missed, unanswered or a second row.
    private func assertOneCompletedRow(_ fixture: VoIPPushFixture, callId: String, video: Bool) async throws {
        try await waitFor("the completed call recorded") {
            try fixture.messages.callHistory().contains { $0.id == callId }
        }
        let rows = try fixture.messages.callHistory().filter { $0.id == callId }
        XCTAssertEqual(rows.count, 1, "not exactly one Calls-tab row for the call")
        XCTAssertEqual(rows.first?.outcome, .completed)
        XCTAssertEqual(rows.first?.video, video)
        XCTAssertEqual(rows.first?.direction, .outgoing)
        XCTAssertEqual(rows.first?.title, aliceName, "the Calls tab row does not show the trusted name")
        XCTAssertNotNil(rows.first?.connectedAt)
    }

    /// Bob's production pull until he acked every envelope (bounded at three pulls; see CallHistoryRecordingTests).
    private func deliver(_ fixture: VoIPPushFixture, _ envelopes: [IncomingEnvelope]) async throws {
        try fixture.serve(envelopes)
        for _ in 0 ..< 3 {
            _ = try await fixture.delivery.handlePush()
            let acked = envelopes.allSatisfy { envelope in
                !fixture.bob.server.requests("DELETE /v1/messages/\(envelope.guid)").isEmpty
            }
            if acked {
                return
            }
        }
        XCTFail("Bob never acked the delivered envelopes")
    }

    /// Waits for `condition` on the effect itself, bounded at 5 s (never a fixed sleep before asserting).
    private func waitFor(_ what: String, _ condition: @MainActor () async throws -> Bool) async throws {
        let deadline = Date().addingTimeInterval(5)
        while try await !condition() {
            guard Date() < deadline else {
                return XCTFail("timed out waiting for \(what)")
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}
