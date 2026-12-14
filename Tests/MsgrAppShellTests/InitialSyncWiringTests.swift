import Foundation
import GRDB
import MsgrAPI
@testable import MsgrAppShell
import MsgrCore
@testable import MsgrProtocol
import MsgrRegistration
@testable import MsgrStorage
import XCTest

/// MSGR-32.13-IOS: the SIGNALS, not just the handlers — a linked device's live delivery must install the importer, the
/// shell's model must really send the request through the production sender on the shared database, a device that
/// already imported must send nothing, and the primary must keep its producer and never get an importer. A handler that
/// is never installed or a request that is never sent would leave the overlay up forever with every unit test green.
@MainActor
final class InitialSyncWiringTests: XCTestCase {
    private func environment(_ fixture: ShellFixture, client: MsgrClient? = nil) -> AppEnvironment {
        var environment = AppEnvironment(
            baseURL: fixture.server.client.baseURL,
            keychain: fixture.keychain,
            database: fixture.launch,
            preferences: PrivacyPreferencesCache(database: fixture.launch),
            profiles: ProfileHub(database: fixture.launch, baseURL: fixture.server.client.baseURL),
            attachmentStore: EncryptedAttachmentStore(root: fixture.directory.appendingPathComponent("attachments")),
            attachmentTransport: URLSessionAttachmentTransport()
        )
        environment.snapshotRequestClient = client ?? fixture.server.client
        return environment
    }

    private func linked(_ fixture: ShellFixture) -> DeviceCredential {
        DeviceCredential(aci: fixture.credential.aci, deviceId: 2, password: "pw")
    }

    // MARK: - Delivery installs the importer only on a linked device

    func testALinkedDevicesProcessorHandsChunksToTheImporterAndThePrimaryKeepsItsProducer() async throws {
        let fixture = try ShellFixture()
        defer { fixture.remove() }
        let environment = environment(fixture)
        let hooks = DeliveryModel.Hooks(afterDrain: {}, onNewText: { _ in }, onReplaced: {}, onAttachmentAcked: {})

        let linkedParts = try environment.makeDeliveryParts(
            hooks: hooks, client: fixture.server.client, credential: linked(fixture)
        )
        let primaryParts = try environment.makeDeliveryParts(
            hooks: hooks, client: fixture.server.client, credential: fixture.credential
        )

        let importer = await linkedParts.coordinator.processor.snapshotChunkHandler
        XCTAssertTrue(importer is LinkedStateImporter, "a linked device's delivery drops the phone's chunks")
        let phoneChunks = await primaryParts.coordinator.processor.snapshotChunkHandler
        XCTAssertNil(phoneChunks, "the phone must never import")
        let producer = await primaryParts.coordinator.processor.snapshotHandler
        XCTAssertTrue(producer is LinkedStateSnapshotCoordinator, "the phone still answers requests")
    }

    // MARK: - The shell's model

    func testThePrimaryHasNothingToWaitFor() throws {
        let fixture = try ShellFixture()
        defer { fixture.remove() }

        XCTAssertNil(environment(fixture).makeInitialSync(credential: fixture.credential, privacy: nil, history: nil))
    }

    func testResumeRequestsTheStateFromDevice1ThroughTheProductionSender() async throws {
        let fixture = try ShellFixture()
        defer { fixture.remove() }
        let credential = linked(fixture)
        let route = "GET /v1/keys/\(credential.aci)/1"
        // The linked device's own client (its credential's device id is 2), served by a stub that has no phone yet.
        let relay = RouteStubURLProtocol.makeServer(credential: credential)
        relay.on(route, RouteResponse.json(404, "{}"))
        let model = try XCTUnwrap(
            environment(fixture, client: relay.client).makeInitialSync(
                credential: credential, privacy: nil, history: nil
            )
        )

        model.resume()
        await model.pending?.value

        XCTAssertEqual(model.state, .syncing(received: 0, total: 0), "the overlay is up while nothing was imported")
        XCTAssertEqual(model.requestCount, 1)
        let seen = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in relay.requests(route).count == 1 }, object: nil
        )
        await fulfillment(of: [seen], timeout: 30)
        model.stop()
    }

    func testADeviceThatAlreadyImportedSendsNothingAndNeverShowsTheOverlay() async throws {
        let fixture = try ShellFixture()
        defer { fixture.remove() }
        let credential = linked(fixture)
        let settings = LinkedStateImportData.Settings(
            readReceipts: true, typingIndicators: true, linkPreviews: true, defaultTimerSeconds: 0,
            numberVisibility: .everyone, findByNumber: .everyone, username: nil
        )
        try LinkedStateImportStore(database: fixture.database).importInitialState(
            LinkedStateImportData(contacts: [], groups: [], conversations: [], settings: settings),
            snapshotId: "snap", timestamp: 1
        )
        let model = try XCTUnwrap(
            environment(fixture).makeInitialSync(credential: credential, privacy: nil, history: nil)
        )

        model.resume()
        await model.pending?.value

        XCTAssertEqual(model.state, .complete)
        XCTAssertFalse(model.isSyncing)
        XCTAssertEqual(model.requestCount, 0)
        XCTAssertTrue(fixture.server.requests.isEmpty, "a completed device asked the relay for anything")
    }

    func testAnImportThatLandsOnTheProductionImporterDismissesTheOverlay() async throws {
        let fixture = try ShellFixture()
        defer { fixture.remove() }
        let credential = linked(fixture)
        let environment = environment(fixture)
        fixture.server.on("GET /v1/keys/\(credential.aci)/1", RouteResponse.json(404, "{}"))
        let model = try XCTUnwrap(environment.makeInitialSync(credential: credential, privacy: nil, history: nil))
        model.resume()
        await model.pending?.value
        XCTAssertTrue(model.isSyncing)

        // The phone's published vector, as the only chunk of one response, through the process-wide feed.
        let importer = try XCTUnwrap(
            environment.makeSnapshotChunkHandler(credential: credential, database: fixture.database)
        )
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/linked-initial-state-vector.json")
        let vector = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let snapshot = try Data(XCTUnwrap(vector["snapshot"] as? String).utf8)
        let chunk = try XCTUnwrap(ContentDocument.SnapshotChunk(
            timestamp: 1_800_000_900_000, snapshotId: "5b1e2c3d-4f5a-4b6c-8d7e-9f0a1b2c3d4e",
            index: 0, total: 1, data: snapshot
        ))
        await importer.receive(IncomingSnapshotChunk(chunk: chunk))

        await awaitLinkState("the overlay was dismissed by the completion marker") { model.state == .complete }
        XCTAssertTrue(try LinkedStateImportStore(database: fixture.database).isInitialSyncComplete())
        let alice = try await fixture.database.queue.read { db in
            try Int.fetchOne(db, sql: "SELECT count(*) FROM conversations WHERE id = 'conv-alice'")
        }
        XCTAssertEqual(alice, 1, "the imported conversation is in the store the chat list observes")
    }

    // MARK: - Onboarding never covers a linked device's overlay

    func testALinkedDeviceNeverWaitsOnOnboardingSoTheOverlayDrawsOverTheSplitView() async throws {
        let fixture = try ShellFixture()
        defer { fixture.remove() }
        let gate = environment(fixture).makeOnboarding(credential: linked(fixture), privacy: nil)

        await gate.resolve()

        XCTAssertFalse(gate.blocksTabs, "onboarding would hide the adaptive root the overlay is drawn over")
    }
}
