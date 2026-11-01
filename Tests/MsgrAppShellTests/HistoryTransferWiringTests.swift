import Foundation
import MsgrAPI
@testable import MsgrAppShell
import MsgrCore
import MsgrProtocol
import MsgrSecurity
import MsgrSettingsFeature
import MsgrStorage
import XCTest

/// MSGR-7.6-IOS: the shell's history decision over the real shared database and encrypted attachment store, a stubbed
/// relay and a recording object transport. A decision needs the link session `LiveDeviceLinking` recorded (once), a
/// device that is still linked, and only then uploads ciphertext parts and relays one envelope to the link address.
final class HistoryTransferWiringTests: XCTestCase {
    private var directory: URL?
    private static let credential = DeviceCredential(
        aci: "00000000-0000-4000-8000-000000000001",
        deviceId: 1,
        password: "pw"
    )
    private static let session = LinkSession(
        aci: "00000000-0000-4000-8000-000000000001",
        linkCode: "L",
        address: "abc",
        publicKey: Data([0x05] + Array(repeating: 0x7B, count: 32))
    )

    override func setUpWithError() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("HistoryTransferWiringTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func live(
        server: RouteStubURLProtocol.Server,
        transport: RecordingObjectTransport,
        sessions: LinkSessionSlot
    ) throws -> LiveHistoryTransfer {
        let root = try XCTUnwrap(directory)
        let keychain = InMemoryKeychain()
        let url = root.appendingPathComponent(MsgrDatabase.fileName)
        return LiveHistoryTransfer(
            database: LaunchDatabase { () throws(MsgrStorageError) in
                try MsgrDatabase.open(at: url, keychain: keychain)
            },
            client: server.client,
            attachments: EncryptedAttachmentStore(root: root.appendingPathComponent("attachments")),
            transport: transport,
            sessions: sessions,
            now: { Date(timeIntervalSince1970: 1_800_000_000) }
        )
    }

    private static func devices(_ ids: [Int]) -> RouteResponse {
        let rows = ids.map { #"{"deviceId":\#($0),"name":null,"created":1,"lastSeen":2}"# }
        return .json(200, #"{"devices":[\#(rows.joined(separator: ","))]}"#)
    }

    private static func uploadURL() -> RouteResponse {
        .json(
            200,
            #"{"attachmentId":"\#(UUID().uuidString.lowercased())","uploadUrl":"https://objects.test/o","#
                + #""uploadHeaders":{"content-length":"1"}}"#
        )
    }

    func testTheSlotHandsASessionOutOnce() {
        let slot = LinkSessionSlot()
        XCTAssertNil(slot.take())
        slot.store(Self.session)
        XCTAssertEqual(slot.take(), Self.session)
        XCTAssertNil(slot.take(), "one decision per link session")
    }

    func testWithoutALinkSessionNothingIsSent() async throws {
        let server = RouteStubURLProtocol.makeServer(credential: Self.credential)
        let transport = RecordingObjectTransport()
        let history = try live(server: server, transport: transport, sessions: LinkSessionSlot())

        do throws(HistoryTransferError) {
            try await history.complete(.transfer, deviceId: 2)
            XCTFail("no link session, no transfer")
        } catch {
            XCTAssertEqual(error, .recipientUnavailable)
        }
        XCTAssertTrue(server.requests.isEmpty)
        XCTAssertTrue(transport.puts.isEmpty)
    }

    func testARevokedDeviceGetsNoUploadAndNoEnvelope() async throws {
        let server = RouteStubURLProtocol.makeServer(credential: Self.credential)
        server.on("GET /v1/devices", Self.devices([1]))
        let transport = RecordingObjectTransport()
        let sessions = LinkSessionSlot()
        sessions.store(Self.session)
        let history = try live(server: server, transport: transport, sessions: sessions)

        do throws(HistoryTransferError) {
            try await history.complete(.transfer, deviceId: 2)
            XCTFail("an unlinked device must get nothing")
        } catch {
            XCTAssertEqual(error, .recipientUnavailable)
        }
        XCTAssertEqual(server.requests.map(RouteStubURLProtocol.route(of:)), ["GET /v1/devices"])
        XCTAssertTrue(transport.puts.isEmpty)
    }

    func testAnApprovedTransferUploadsCiphertextThenRelaysOneEnvelope() async throws {
        let server = RouteStubURLProtocol.makeServer(credential: Self.credential)
        server.on("GET /v1/devices", Self.devices([1, 2]))
        server.on("POST /v1/attachments/upload-url", Self.uploadURL(), Self.uploadURL())
        server.on("PUT /v1/provisioning/abc", RouteResponse(status: 204, body: Data()))
        let transport = RecordingObjectTransport()
        let sessions = LinkSessionSlot()
        sessions.store(Self.session)
        let history = try live(server: server, transport: transport, sessions: sessions)

        try await history.complete(.transfer, deviceId: 2)

        XCTAssertEqual(
            server.requests.map(RouteStubURLProtocol.route(of:)),
            [
                "GET /v1/devices", "POST /v1/attachments/upload-url", "POST /v1/attachments/upload-url",
                "GET /v1/devices", "PUT /v1/provisioning/abc",
            ],
            "manifest and index go up as ciphertext, the device list is re-read, then the one decision envelope"
        )
        XCTAssertEqual(transport.puts.count, 2)
        XCTAssertNil(sessions.take(), "the session was used")
    }

    func testADeviceUnlinkedDuringTheUploadGetsNoEnvelopeAndNoPartsStay() async throws {
        let server = RouteStubURLProtocol.makeServer(credential: Self.credential)
        server.on("GET /v1/devices", Self.devices([1, 2]), Self.devices([1]))
        server.on("POST /v1/attachments/upload-url", Self.uploadURL(), Self.uploadURL())
        server.on("PUT /v1/provisioning/abc", RouteResponse(status: 204, body: Data()))
        let transport = RecordingObjectTransport()
        let sessions = LinkSessionSlot()
        sessions.store(Self.session)
        let history = try live(server: server, transport: transport, sessions: sessions)

        do throws(HistoryTransferError) {
            try await history.complete(.transfer, deviceId: 2)
            XCTFail("a device unlinked during the upload must get nothing")
        } catch {
            XCTAssertEqual(error, .recipientUnavailable)
        }
        XCTAssertEqual(
            server.requests.map(RouteStubURLProtocol.route(of:)),
            [
                "GET /v1/devices", "POST /v1/attachments/upload-url", "POST /v1/attachments/upload-url",
                "GET /v1/devices",
            ],
            "no decision envelope after the device left"
        )
        let outbox = try EncryptedAttachmentStore(root: XCTUnwrap(directory).appendingPathComponent("attachments"))
            .outbox
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: outbox.path)) ?? []
        XCTAssertEqual(leftovers.filter { $0.hasPrefix("history-") }, [], "a failed transfer leaves no sealed parts")
    }

    func testStartFreshRelaysOnlyTheDecision() async throws {
        let server = RouteStubURLProtocol.makeServer(credential: Self.credential)
        server.on("GET /v1/devices", Self.devices([1, 2]))
        server.on("PUT /v1/provisioning/abc", RouteResponse(status: 204, body: Data()))
        let transport = RecordingObjectTransport()
        let sessions = LinkSessionSlot()
        sessions.store(Self.session)
        let history = try live(server: server, transport: transport, sessions: sessions)

        try await history.complete(.startFresh, deviceId: 2)

        XCTAssertEqual(
            server.requests.map(RouteStubURLProtocol.route(of:)),
            ["GET /v1/devices", "PUT /v1/provisioning/abc"]
        )
        XCTAssertTrue(transport.puts.isEmpty, "no archive exists")
    }

    #if DEBUG
        func testTheUITestDecisionNeedsItsArgument() {
            XCTAssertNil(UITestHistoryTransfer.make(arguments: []))
            XCTAssertNil(UITestHistoryTransfer.make(arguments: ["-msgr-ui-test-history", "other"]))
            XCTAssertNotNil(UITestHistoryTransfer.make(arguments: ["-msgr-ui-test-history", "fixture"]))
        }

        /// The UI-test decision holds until its gate is released (the probe's `ui-test-history-finish`),
        /// so the UI test can see the progress line; a release that comes first is not lost.
        func testTheUITestDecisionWaitsForItsGate() async throws {
            let gate = UITestHistoryGate()
            let finished = expectation(description: "the fixture decision finished")
            let decision = Task {
                try await UITestHistoryTransfer(gate: gate).complete(.transfer, deviceId: 4)
                finished.fulfill()
            }
            gate.release()
            await fulfillment(of: [finished], timeout: 5)
            try await decision.value

            gate.release()
            try await UITestHistoryTransfer(gate: gate).complete(.startFresh, deviceId: 4)
        }

        /// The history fixture's device service starts at 3 of 5, and its one link adds "iPad" (device 4);
        /// the default fixture stays full and refuses a link.
        func testTheHistoryFixtureLinksOneDevice() async throws {
            let payload = try LinkingQRPayload(UITestHistoryTransfer.scannedCode)
            let service = PrivacySettingsFixture.historyDeviceService()
            let before = try await service.devices()
            XCTAssertEqual(before.map(\.id), [1, 2, 3])

            try await service.link(payload)

            let after = try await service.devices()
            XCTAssertEqual(after.map(\.id), [1, 2, 3, 4])
            XCTAssertEqual(after.last?.name, "iPad")
            let full = PrivacySettingsFixture.DeviceService()
            do throws(DeviceLinkError) {
                try await full.link(payload)
                XCTFail("the full fixture account must refuse a link")
            } catch {
                guard case .limitReached = error else {
                    return XCTFail("expected the limit, got \(error)")
                }
            }
        }
    #endif
}

/// Records each object PUT (the file's bytes) and answers 2xx.
final class RecordingObjectTransport: AttachmentObjectTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [Data] = []

    var puts: [Data] {
        lock.withLock { recorded }
    }

    func put(fileAt file: URL, to _: URL, headers _: [String: String]) async throws(MsgrAPIError) {
        let data = (try? Data(contentsOf: file)) ?? Data()
        lock.withLock { recorded.append(data) }
    }

    func get(from _: URL) async throws(MsgrAPIError) -> URL {
        throw .missingCredential
    }
}
