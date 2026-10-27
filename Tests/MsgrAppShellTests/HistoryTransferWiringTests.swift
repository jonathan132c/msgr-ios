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
                "PUT /v1/provisioning/abc",
            ],
            "the manifest and the index go up as ciphertext before the one decision envelope"
        )
        XCTAssertEqual(transport.puts.count, 2)
        XCTAssertNil(sessions.take(), "the session was used")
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
