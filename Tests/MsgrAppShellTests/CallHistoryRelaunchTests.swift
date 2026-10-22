import Foundation
@testable import MsgrAppShell
import MsgrCore
@testable import MsgrProtocol
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-8.8-IOS AC2: call history recorded through the coordinator's lifecycle survives a relaunch — the SQLCipher
/// file is closed and reopened with the same Keychain key (what a cold launch does; a UI-test launch uses a throwaway
/// database per launch, so this is the relaunch proof) — and the Calls tab's model shows it, named by the trusted
/// conversation title.
@MainActor
final class CallHistoryRelaunchTests: XCTestCase {
    func testACompletedAndAMissedCallStillDisplayAfterRelaunch() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CallHistoryRelaunch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent(MsgrDatabase.fileName)
        let keychain = InMemoryKeychain()
        let clock = TestClock()
        let (completedId, missedId) = try await recordCompletedAndMissedCall(at: url, keychain: keychain, clock: clock)

        // Relaunch: the same file, the same key; nothing to migrate.
        // Not closed afterwards: the model's observation may still read it (the queue is released with the test).
        let reopened = try MsgrDatabase.open(at: url, keychain: keychain)
        XCTAssertEqual(reopened.migrationsAppliedAtOpen, [])
        let model = CallHistoryModel(
            makeStore: { MessageStore(database: reopened) },
            now: { clock.now },
            calendar: Calendar(identifier: .gregorian),
            locale: Locale(identifier: "en_GB")
        )
        model.start()
        defer { model.stop() }
        try await waitFor("the Calls tab rows") { model.rows.count == 2 }

        XCTAssertEqual(model.rows.map(\.id), [completedId, missedId], "newest first")
        XCTAssertEqual(model.rows.map(\.name), [CallKitFixture.peerName, CallKitFixture.peerName])
        XCTAssertEqual(model.rows.map(\.detail), ["Incoming voice call · 0:42", "Missed voice call"])
        XCTAssertEqual(model.rows.map(\.isMissed), [false, true])
        for row in model.rows {
            XCTAssertFalse(row.accessibilityLabel.contains(CallKitFixture.peer), "a row shows the aci")
        }
        let completed = try XCTUnwrap(try MessageStore(database: reopened).callHistory().first { $0.id == completedId })
        XCTAssertEqual(completed.direction, .incoming)
        XCTAssertEqual(completed.outcome, .completed)
        XCTAssertNotNil(completed.connectedAt)
        XCTAssertEqual(completed.endedAt.map { $0 - (completed.connectedAt ?? 0) }, 42000)
    }

    /// The first launch: through the coordinator, a stale offer (missed), then a fresh one that is accepted,
    /// connects and is hung up 42 s later (completed); then the database is closed.
    private func recordCompletedAndMissedCall(
        at url: URL,
        keychain: InMemoryKeychain,
        clock: TestClock
    ) async throws -> (completed: String, missed: String) {
        let first = try MsgrDatabase.open(at: url, keychain: keychain)
        try ConversationStore(database: first).insertConversation(NewConversation(
            id: "mara",
            kind: .direct,
            title: CallKitFixture.peerName,
            recipientAci: CallKitFixture.peer
        ))
        let messages = MessageStore(database: first)
        let peers = InertCallPeers()
        let recording = CallHistoryRecorder.make(store: { messages }, now: { clock.now })
        let coordinator = CallCoordinator(
            signaling: RecordingCallSignaling(),
            peers: peers,
            configuration: { video in
                PeerConnectionConfiguration(iceServers: [], iceTransportPolicy: .relay, video: video)
            },
            camera: GrantedCallCamera(),
            clock: PreKeyClock { clock.now },
            observers: [recording.observer]
        )
        let collected = await CallEventCollector.start(coordinator)
        let missedId = CallKitFixture.newCallId()
        try await coordinator.receive(CallKitFixture.offer(callId: missedId, age: 61, clock: clock))
        let completedId = CallKitFixture.newCallId()
        try await coordinator.receive(CallKitFixture.offer(callId: completedId, age: 0, clock: clock))
        await coordinator.accept(callId: completedId)
        peers.emit(.state(.connected))
        try await waitFor("connected") {
            let handled = await recording.recorder.eventsHandled
            return collected.events.contains(.phase(callId: completedId, .connected))
                && handled >= collected.events.count
        }
        clock.advance(seconds: 42)
        await coordinator.hangup(callId: completedId)
        try await waitFor("both calls stored") { try messages.callHistory().count == 2 }
        try first.close()
        return (completedId, missedId)
    }

    /// Waits for `condition`, bounded at 5 s (never a fixed sleep before asserting).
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
