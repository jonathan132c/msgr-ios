import Foundation
import MsgrAPI
@testable import MsgrAppShell
import MsgrCore
@testable import MsgrProtocol
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-8.8-IOS AC3, "captured logs contain no SDP, ICE or key material": a whole call — a real sealed offer whose SDP
/// carries a DTLS fingerprint, remote and local ICE candidates, accept, connect, hangup — runs through the PRODUCTION
/// path (`DeliveryModel` → `EnvelopeProcessor` → the ONE `CallCoordinator` → `CallHistoryRecorder` →
/// `MessageStore.recordCall`) and is then read by the Calls tab's `CallHistoryModel`, while `ProcessLogCapture`
/// captures everything the process writes to stdout, stderr and the unified log. The capture proves it can see (its
/// canary is read back on every channel) before the absence of SDP, ICE and key material in it is believed.
@MainActor
final class CallHistoryLogCaptureTests: XCTestCase {
    private let aliceName = "alice.42"
    private let fingerprint = "a=fingerprint:sha-256 7B:0E:51:C3:9A:44:D2:18:6F:A0:3C:91:E5:22:B7:08"
    private let remoteCandidate = "candidate:842163049 1 udp 1677729535 203.0.113.7 49152 typ srflx raddr 0.0.0.0"
    private let localCandidate = "candidate:1467250027 1 udp 41885439 198.51.100.23 3478 typ relay raddr 0.0.0.0"

    func testACompletedCallAndTheCallsTabLogNoSDPICEOrKeyMaterial() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let username = try XCTUnwrap(Username(aliceName))
        try PeerProfileStore(database: fixture.bob.database).rememberUsername(aci: fixture.aliceAci, username: username)
        let secrets = try keyMaterial(fixture)

        let capture = try ProcessLogCapture()
        let callId = try await runCompletedCall(fixture)
        let calls = try await callsTabRows(fixture)
        let captured = try await capture.finish()

        // The path ran: the call is recorded and the Calls tab drew it by the trusted name.
        XCTAssertEqual(try fixture.messages.callHistory().first { $0.id == callId }?.outcome, .completed)
        XCTAssertEqual(calls.map(\.name), [aliceName])

        let sdp = ["v=0\r\n", fingerprint, "7B:0E:51:C3:9A:44:D2:18", "a=fingerprint"]
        let ice = [remoteCandidate, localCandidate, "candidate:", "203.0.113.7", "198.51.100.23"]
        for marker in sdp + ice + secrets {
            XCTAssertFalse(
                captured.all.contains(marker),
                "a captured log carries SDP / ICE / key material (\(marker.prefix(24))…)"
            )
        }
    }

    // MARK: The call

    /// Alice offers (SDP with a fingerprint), trickles a candidate; Bob accepts, gathers a candidate, connects and
    /// hangs up after 2:26. Returns the callId once the recorder stored it.
    private func runCompletedCall(_ fixture: VoIPPushFixture) async throws -> String {
        let collected = await CallEventCollector.start(fixture.coordinator)
        let callId = UUID().uuidString.lowercased()
        let sdp = "v=0\r\no=- 4611 2 IN IP4 203.0.113.7\r\n\(fingerprint)\r\na=setup:actpass\r\n"
        let offer = try XCTUnwrap(CallContent(callId: callId, type: .offer, sdp: sdp))
        try await deliver(fixture, [fixture.sealed(offer)])
        try await waitFor("the call rang") {
            collected.events.contains(where: Self.isIncoming)
        }

        let candidate = CallContent.Candidate(candidate: remoteCandidate, sdpMLineIndex: 0, sdpMid: "0")
        let ice = try XCTUnwrap(CallContent(callId: callId, type: .ice, candidates: [candidate]))
        try await deliver(fixture, [fixture.sealed(ice)])

        fixture.clock.advance(seconds: 3)
        await fixture.coordinator.accept(callId: callId)
        fixture.peers.emit(.localCandidate(CallContent.Candidate(
            candidate: localCandidate,
            sdpMLineIndex: 0,
            sdpMid: "0"
        )))
        fixture.peers.emit(.selectedCandidatePair(localType: "relay", remoteType: "srflx"))
        fixture.peers.emit(.state(.connected))
        try await waitFor("connected and recorded") {
            let events = collected.events
            let handled = await fixture.history.eventsHandled
            return events.contains(.phase(callId: callId, .connected)) && handled >= events.count
        }
        fixture.clock.advance(seconds: 146)
        await fixture.coordinator.hangup(callId: callId)
        try await waitFor("the completed call") {
            try fixture.messages.callHistory().contains { $0.id == callId }
        }
        return callId
    }

    /// The Calls tab's model over Bob's store, until it drew the recorded call.
    private func callsTabRows(_ fixture: VoIPPushFixture) async throws -> [CallHistoryRow] {
        let messages = fixture.messages
        let clock = fixture.clock
        let model = CallHistoryModel(makeStore: { messages }, now: { clock.now })
        model.start()
        defer { model.stop() }
        try await waitFor("the Calls tab row") { model.state == .loaded && !model.rows.isEmpty }
        return model.rows
    }

    // MARK: Helpers

    /// Bob's Keychain secrets (the SQLCipher key, the identity key pair) in every form a log line could spell them.
    private func keyMaterial(_ fixture: VoIPPushFixture) throws -> [String] {
        let items = try [KeychainItem.dbKey, .identityKeyPair].map { item in
            try XCTUnwrap(try fixture.bob.keychain.get(item), "no \(item.rawValue) in the fixture keychain")
        }
        return items.flatMap { data in
            [data.base64EncodedString(), data.map { String(format: "%02x", $0) }.joined()]
        }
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

    private nonisolated static func isIncoming(_ event: CallEvent) -> Bool {
        guard case .incoming = event else { return false }
        return true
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
