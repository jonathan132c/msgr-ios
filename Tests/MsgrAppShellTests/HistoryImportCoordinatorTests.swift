import Foundation
import GRDB
import MsgrAPI
@testable import MsgrAppShell
import MsgrProtocol
import MsgrRegistration
@testable import MsgrStorage
import XCTest

/// MSGR-32.14-IOS AC3: the history import runs only AFTER the initial-state completion marker, over a real throwaway
/// SQLCipher database and the production importer; Start fresh runs no importer at all; and the four ways the wait can
/// end without an import — the timer, an explicit stop, a closed socket, a refused frame — stay distinct.
@MainActor
final class HistoryImportCoordinatorTests: XCTestCase {
    private static let binding = HistoryTransferEnvelope.Binding(
        aci: "00000000-0000-4000-8000-000000000001", deviceId: 2, linkCode: "L"
    )

    /// Counts importer constructions and records whether the marker existed at that moment.
    private final class Spy {
        var constructions = 0
        var markerAtConstruction: [Bool] = []
        var states: [HistoryImportState] = []
    }

    private struct Rig {
        let coordinator: HistoryImportCoordinator
        let channel: FakeProvisioningChannel
        let spy: Spy
        let fixture: ShellFixture
    }

    private func makeRig(
        _ built: HistoryUITestArchive.Built?,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { _ in try await Task.sleep(for: .seconds(3600)) }
    ) throws -> Rig {
        let fixture = try ShellFixture()
        let channel = FakeProvisioningChannel(address: "ui-test-history")
        let key = try XCTUnwrap(built?.key)
        let spy = Spy()
        let database = fixture.database
        let attachments = EncryptedAttachmentStore(root: fixture.directory.appendingPathComponent("attachments"))
        let fetcher = UITestHistoryImport.Fetcher(parts: built?.parts ?? [:])
        let coordinator = HistoryImportCoordinator(
            handoff: HistoryHandoff(channel: channel, key: key, binding: Self.binding, linkStartedAt: 1),
            sleep: sleep
        ) { linkStartedAt in
            spy.constructions += 1
            let marker = try? LinkedStateImportStore(database: database).isInitialSyncComplete()
            spy.markerAtConstruction.append(marker ?? false)
            return HistoryImporter(
                fetcher: fetcher, attachments: attachments, store: HistoryImportStore(database: database),
                now: { Int64(Date().timeIntervalSince1970 * 1000) }, linkStartedAt: linkStartedAt
            )
        }
        coordinator.observer = { spy.states.append($0) }
        return Rig(coordinator: coordinator, channel: channel, spy: spy, fixture: fixture)
    }

    private func transfer(corrupt: Bool = false) throws -> HistoryUITestArchive.Built {
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        return try XCTUnwrap(
            HistoryUITestArchive.transfer(
                binding: Self.binding, conversations: UITestHistoryImport.conversations,
                messages: UITestHistoryImport.messages(now: now), now: now, corrupt: corrupt
            )
        )
    }

    private func waitFor(_ rig: Rig, _ description: String, _ predicate: @escaping (HistoryImportState) -> Bool) async {
        if predicate(rig.coordinator.state) {
            return
        }
        let signal = expectation(description: description)
        signal.assertForOverFulfill = false
        let previous = rig.coordinator.observer
        rig.coordinator.observer = { state in
            previous?(state)
            if predicate(state) {
                signal.fulfill()
            }
        }
        await fulfillment(of: [signal], timeout: 30)
    }

    private func landInitialState(_ fixture: ShellFixture) async throws {
        let importer = LinkedStateImporter(
            store: LinkedStateImportStore(database: fixture.database), progress: InitialStateProgressFeed()
        )
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/linked-initial-state-vector.json")
        let vector = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let chunk = try XCTUnwrap(ContentDocument.SnapshotChunk(
            timestamp: 1_800_000_900_000, snapshotId: "5b1e2c3d-4f5a-4b6c-8d7e-9f0a1b2c3d4e", index: 0, total: 1,
            data: Data(XCTUnwrap(vector["snapshot"] as? String).utf8)
        ))
        await importer.receive(IncomingSnapshotChunk(chunk: chunk))
    }

    private func count(_ fixture: ShellFixture, _ sql: String) throws -> Int {
        try fixture.database.queue.read { db in try Int.fetchOne(db, sql: sql) ?? 0 }
    }

    // MARK: - Order relative to the initial-state marker

    func testTheImporterRunsAfterTheCompletionMarkerAndTheMessagesLandInTheirConversations() async throws {
        let built = try transfer()
        let rig = try makeRig(built)
        defer { rig.fixture.remove() }
        rig.coordinator.start()
        rig.channel.complete(.success(built.decision))
        await waitFor(rig, "the decision is held") { $0 == .holding }

        XCTAssertEqual(rig.spy.constructions, 0, "no importer before the initial state")
        XCTAssertEqual(try count(rig.fixture, "SELECT count(*) FROM messages"), 0)

        try await landInitialState(rig.fixture)
        rig.coordinator.initialStateCompleted()
        await rig.coordinator.settled()

        XCTAssertEqual(rig.coordinator.state, .finished(.imported(messages: 4, media: 0)))
        XCTAssertEqual(rig.spy.markerAtConstruction, [true], "the importer was built after the marker")
        XCTAssertEqual(try count(rig.fixture, "SELECT count(*) FROM messages WHERE conversation_id = 'conv-alice'"), 2)
        XCTAssertEqual(try count(rig.fixture, "SELECT count(*) FROM messages WHERE conversation_id = 'conv-group'"), 1)
        XCTAssertEqual(
            try count(rig.fixture, "SELECT count(*) FROM messages WHERE body = '\(UITestHistoryImport.marker)'"), 1
        )
        XCTAssertGreaterThan(rig.channel.cancelCount, 0, "the socket is closed once the decision has served")
    }

    func testADecisionThatArrivesAfterTheMarkerImportsAtOnce() async throws {
        let built = try transfer()
        let rig = try makeRig(built)
        defer { rig.fixture.remove() }
        try await landInitialState(rig.fixture)
        rig.coordinator.initialStateCompleted()
        rig.coordinator.start()

        rig.channel.complete(.success(built.decision))
        await waitFor(rig, "finished") {
            if case .finished = $0 {
                true
            } else {
                false
            }
        }

        XCTAssertEqual(rig.coordinator.state, .finished(.imported(messages: 4, media: 0)))
        XCTAssertEqual(rig.spy.markerAtConstruction, [true])
    }

    func testACorruptArchiveEndsFinishedWithItsOutcomeAndImportsNothing() async throws {
        let built = try transfer(corrupt: true)
        let rig = try makeRig(built)
        defer { rig.fixture.remove() }
        try await landInitialState(rig.fixture)
        rig.coordinator.start()
        rig.channel.complete(.success(built.decision))
        await waitFor(rig, "holding") { $0 == .holding }

        rig.coordinator.initialStateCompleted()
        await rig.coordinator.settled()

        XCTAssertEqual(rig.coordinator.state, .finished(.digestMismatch))
        XCTAssertEqual(try count(rig.fixture, "SELECT count(*) FROM messages"), 0)
    }

    // MARK: - Start fresh

    func testStartFreshRunsNoImporterAndWritesNothing() async throws {
        let fresh = try XCTUnwrap(HistoryUITestArchive.startFresh(binding: Self.binding))
        let rig = try makeRig(fresh)
        defer { rig.fixture.remove() }
        try await landInitialState(rig.fixture)
        rig.coordinator.start()
        rig.channel.complete(.success(fresh.decision))
        await rig.coordinator.settled()
        rig.coordinator.initialStateCompleted()

        XCTAssertEqual(rig.coordinator.state, .startFresh)
        XCTAssertEqual(rig.spy.constructions, 0, "the importer is never constructed")
        XCTAssertEqual(try count(rig.fixture, "SELECT count(*) FROM messages"), 0)
        XCTAssertEqual(
            try count(rig.fixture, "SELECT count(*) FROM account_state_versions WHERE key = 'history-import'"), 0
        )
        XCTAssertGreaterThan(rig.channel.cancelCount, 0)
    }

    // MARK: - The four ways the wait ends without an import

    func testTheTimerIsTimedOutAndClosesTheSocket() async throws {
        let rig = try makeRig(transfer(), sleep: { _ in })
        defer { rig.fixture.remove() }

        rig.coordinator.start()
        await rig.coordinator.settled()

        XCTAssertEqual(rig.coordinator.state, .timedOut)
        XCTAssertGreaterThan(rig.channel.cancelCount, 0)
        XCTAssertEqual(rig.spy.constructions, 0)
    }

    func testAnExplicitStopIsStoppedNotTimedOut() async throws {
        let rig = try makeRig(transfer())
        defer { rig.fixture.remove() }
        rig.coordinator.start()

        rig.coordinator.stop()
        await rig.coordinator.settled()

        XCTAssertEqual(rig.coordinator.state, .stopped)
        XCTAssertGreaterThan(rig.channel.cancelCount, 0)
        rig.coordinator.stop()
        XCTAssertEqual(rig.coordinator.state, .stopped, "a second stop changes nothing")
    }

    func testAHeldDecisionIsDroppedByStopAndNeverImports() async throws {
        let built = try transfer()
        let rig = try makeRig(built)
        defer { rig.fixture.remove() }
        rig.coordinator.start()
        rig.channel.complete(.success(built.decision))
        await waitFor(rig, "holding") { $0 == .holding }

        rig.coordinator.stop()
        try await landInitialState(rig.fixture)
        rig.coordinator.initialStateCompleted()
        await rig.coordinator.settled()

        XCTAssertEqual(rig.coordinator.state, .stopped)
        XCTAssertEqual(rig.spy.constructions, 0)
        XCTAssertEqual(try count(rig.fixture, "SELECT count(*) FROM messages"), 0)
    }

    func testASocketThatEndsIsClosedAndAMalformedFrameIsRefused() async throws {
        for failure: ProvisioningSocketFailure in [.closed, .network, .expired] {
            let rig = try makeRig(transfer())
            defer { rig.fixture.remove() }
            rig.coordinator.start()
            rig.channel.complete(.failure(failure))
            await rig.coordinator.settled()
            XCTAssertEqual(rig.coordinator.state, .closed, "\(failure)")
        }
        let rig = try makeRig(transfer())
        defer { rig.fixture.remove() }
        rig.coordinator.start()
        rig.channel.complete(.failure(.malformed))
        await rig.coordinator.settled()
        XCTAssertEqual(rig.coordinator.state, .refused)
    }

    func testADecisionForAnotherSessionIsRefused() async throws {
        let rig = try makeRig(transfer())
        defer { rig.fixture.remove() }
        let other = HistoryTransferEnvelope.Binding(aci: Self.binding.aci, deviceId: 2, linkCode: "another-session")
        let foreign = try XCTUnwrap(HistoryUITestArchive.startFresh(binding: other))
        rig.coordinator.start()

        rig.channel.complete(.success(foreign.decision))
        await rig.coordinator.settled()

        XCTAssertEqual(rig.coordinator.state, .refused)
        XCTAssertEqual(rig.spy.constructions, 0)
    }
}
