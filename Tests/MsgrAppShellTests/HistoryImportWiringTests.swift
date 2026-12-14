import Foundation
import GRDB
import MsgrAPI
@testable import MsgrAppShell
import MsgrProtocol
import MsgrRegistration
@testable import MsgrStorage
import XCTest

/// MSGR-32.14-IOS: the SIGNALS, not just the handlers — the hand-off slot gives a link session's socket and key to
/// exactly one taker, a linked device's shell builds the coordinator from it (the primary and a launch without a
/// hand-off build none), and the initial-sync model's completion really reaches the coordinator.
@MainActor
final class HistoryImportWiringTests: XCTestCase {
    private static let binding = HistoryTransferEnvelope.Binding(
        aci: "00000000-0000-4000-8000-000000000001", deviceId: 2, linkCode: "L"
    )

    private func environment(_ fixture: ShellFixture) -> AppEnvironment {
        AppEnvironment(
            baseURL: fixture.server.client.baseURL,
            keychain: fixture.keychain,
            database: fixture.launch,
            preferences: PrivacyPreferencesCache(database: fixture.launch),
            profiles: ProfileHub(database: fixture.launch, baseURL: fixture.server.client.baseURL),
            attachmentStore: EncryptedAttachmentStore(root: fixture.directory.appendingPathComponent("attachments")),
            attachmentTransport: URLSessionAttachmentTransport()
        )
    }

    private func handoff(_ channel: FakeProvisioningChannel) throws -> (HistoryHandoff, HistoryUITestArchive.Built) {
        let built = try XCTUnwrap(HistoryUITestArchive.startFresh(binding: Self.binding))
        return (HistoryHandoff(channel: channel, key: built.key, binding: Self.binding, linkStartedAt: 1), built)
    }

    func testTheSlotHandsOverExactlyOnceAndCancelsAReplacedHandoff() throws {
        let slot = HistoryHandoffSlot()
        let first = FakeProvisioningChannel(address: "first")
        let second = FakeProvisioningChannel(address: "second")
        let (firstHandoff, _) = try handoff(first)
        let (secondHandoff, _) = try handoff(second)

        slot.put(firstHandoff)
        slot.put(secondHandoff)

        XCTAssertEqual(first.cancelCount, 1, "the replaced hand-off's socket is closed")
        XCTAssertTrue(firstHandoff.key.isDiscarded, "and its key dropped")
        XCTAssertEqual(slot.take()?.channel.address, "second")
        XCTAssertNil(slot.take(), "take-once")
        XCTAssertTrue(slot.isEmpty)
        XCTAssertEqual(second.cancelCount, 0)
    }

    func testOnlyALinkedDeviceWithAHandoffGetsACoordinator() throws {
        let fixture = try ShellFixture()
        defer { fixture.remove() }
        let environment = environment(fixture)
        let linked = DeviceCredential(aci: fixture.credential.aci, deviceId: 2, password: "pw")
        let channel = FakeProvisioningChannel(address: "live")
        let (handoff, _) = try handoff(channel)
        AppEnvironment.historyHandoffs.put(handoff)
        defer { _ = AppEnvironment.historyHandoffs.take() }

        XCTAssertNil(
            environment.makeHistoryImport(credential: fixture.credential), "the primary has no history to receive"
        )
        XCTAssertFalse(AppEnvironment.historyHandoffs.isEmpty, "and takes nothing")

        let coordinator = try XCTUnwrap(environment.makeHistoryImport(credential: linked))
        XCTAssertTrue(AppEnvironment.historyHandoffs.isEmpty, "the coordinator took the hand-off")
        XCTAssertNil(environment.makeHistoryImport(credential: linked), "a second shell build has nothing to wait with")
        coordinator.stop()
        XCTAssertEqual(coordinator.state, .stopped)
        XCTAssertGreaterThan(channel.cancelCount, 0)
    }

    /// A coordinator over the fixture's database whose importer is the production one.
    private func makeCoordinator(
        _ fixture: ShellFixture,
        channel: FakeProvisioningChannel,
        built: HistoryUITestArchive.Built,
        now: Int64
    ) -> HistoryImportCoordinator {
        let database = fixture.database
        let attachments = EncryptedAttachmentStore(root: fixture.directory.appendingPathComponent("a"))
        return HistoryImportCoordinator(
            handoff: HistoryHandoff(channel: channel, key: built.key, binding: Self.binding, linkStartedAt: now),
            sleep: { _ in try await Task.sleep(for: .seconds(3600)) },
            makeImporter: { linkStartedAt in
                HistoryImporter(
                    fetcher: UITestHistoryImport.Fetcher(parts: built.parts),
                    attachments: attachments,
                    store: HistoryImportStore(database: database),
                    now: { Int64(Date().timeIntervalSince1970 * 1000) },
                    linkStartedAt: linkStartedAt
                )
            }
        )
    }

    /// The initial-sync model's completion calls the coordinator: a held decision imports when the marker lands.
    func testTheInitialSyncCompletionReachesTheCoordinator() async throws {
        let fixture = try ShellFixture()
        defer { fixture.remove() }
        let environment = environment(fixture)
        let linked = DeviceCredential(aci: fixture.credential.aci, deviceId: 2, password: "pw")
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let built = try XCTUnwrap(
            HistoryUITestArchive.transfer(
                binding: Self.binding, conversations: UITestHistoryImport.conversations,
                messages: UITestHistoryImport.messages(now: now), now: now, corrupt: false
            )
        )
        let channel = FakeProvisioningChannel(address: "live")
        let database = fixture.database
        let coordinator = makeCoordinator(fixture, channel: channel, built: built, now: now)
        coordinator.start()
        channel.complete(.success(built.decision))
        let held = expectation(description: "the decision is held")
        held.assertForOverFulfill = false
        coordinator.observer = {
            if $0 == .holding {
                held.fulfill()
            }
        }
        if coordinator.state != .holding {
            await fulfillment(of: [held], timeout: 30)
        }
        let model = try XCTUnwrap(environment.makeInitialSync(credential: linked, privacy: nil, history: coordinator))
        try LinkedStateImportStore(database: database).importInitialState(
            LinkedStateImportData(
                contacts: [], groups: [], conversations: [],
                settings: .init(
                    readReceipts: true, typingIndicators: true, linkPreviews: true, defaultTimerSeconds: 0,
                    numberVisibility: .everyone, findByNumber: .everyone, username: nil
                )
            ),
            snapshotId: "snap", timestamp: 1
        )

        model.resume()
        await model.pending?.value
        await coordinator.settled()

        XCTAssertEqual(model.state, .complete)
        guard case .finished = coordinator.state else {
            return XCTFail("the completion never reached the coordinator: \(coordinator.state)")
        }
        let marker = try await database.queue.read { db in
            try Int.fetchOne(db, sql: "SELECT count(*) FROM account_state_versions WHERE key = 'history-import'")
        }
        XCTAssertEqual(marker, 1)
    }
}
