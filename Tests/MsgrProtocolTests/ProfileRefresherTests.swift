import Foundation
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-2.9-IOS: which failures a profile fetch retries, its per-peer backoff, and that overlapping refreshes never
/// fetch the same peer twice.
final class ProfileRefresherTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testTransientFailuresAreRetriedAndOtherRefusalsAreNot() {
        XCTAssertTrue(ProfileRefresher.isTransient(.transport(URLError(.notConnectedToInternet))))
        XCTAssertTrue(ProfileRefresher.isTransient(.http(status: 503, body: Data())))
        XCTAssertTrue(ProfileRefresher.isTransient(.http(status: 408, body: Data())))
        XCTAssertTrue(ProfileRefresher.isTransient(.rateLimited(retryAfter: 3)))
        XCTAssertTrue(ProfileRefresher.isTransient(.unauthorized))
        XCTAssertFalse(ProfileRefresher.isTransient(.http(status: 400, body: Data())))
        XCTAssertFalse(ProfileRefresher.isTransient(.undecodableResponse(status: 200)))
    }

    func testAFailureBacksOffOnTheUploadScheduleAndOnlyThenRetries() async throws {
        let party = try ProtocolFixture.party(in: XCTUnwrap(directory))
        let peers = PeerProfileStore(database: party.database)
        let aci = UUID().uuidString.lowercased()
        try peers.learnProfileKey(aci: aci, key: Data(repeating: 7, count: 32))
        let server = ProtocolFixture.server()
        server.on("GET /v1/profile/\(aci)", RouteResponse.transportFailure)
        let now = Locked(Date(timeIntervalSince1970: 1000))
        let refresher = ProfileRefresher(peers: peers, client: server.client, clock: PreKeyClock { now.value })

        let first = await refresher.refreshPending()
        XCTAssertEqual(first, 0)
        XCTAssertEqual(try peers.profile(aci: aci)?.nextFetchAt, 1_001_000, "1 s after the first failure")
        _ = await refresher.refreshPending()
        XCTAssertEqual(server.requests("GET /v1/profile/\(aci)").count, 1, "retried inside the backoff")

        now.mutate { $0 = $0.addingTimeInterval(1) }
        _ = await refresher.refreshPending()
        XCTAssertEqual(server.requests("GET /v1/profile/\(aci)").count, 2)
        XCTAssertEqual(try peers.profile(aci: aci)?.nextFetchAt, 1_003_000, "2 s after the second")
        XCTAssertEqual(try peers.profile(aci: aci)?.fetchAttempts, 2)
    }

    func testOverlappingRefreshesFetchAPeerOnce() async throws {
        let party = try ProtocolFixture.party(in: XCTUnwrap(directory))
        let peers = PeerProfileStore(database: party.database)
        let aci = UUID().uuidString.lowercased()
        let key = Data(repeating: 9, count: 32)
        try peers.learnProfileKey(aci: aci, key: key)
        let server = ProtocolFixture.server()
        let route = "GET /v1/profile/\(aci)"
        let body = try MsgrWire.makeEncoder().encode(ProfileResponse(
            nameCiphertext: ProfileCipher.sealText("Mara", field: .name, profileKey: key),
            aboutCiphertext: ProfileCipher.sealText("", field: .about, profileKey: key),
            identityKey: "BQ==",
            avatarUrl: nil
        ))
        server.on(route, RouteResponse(status: 200, body: body))
        let arrived = expectation(description: "the first fetch is in flight")
        server.hold(route) { arrived.fulfill() }
        let refresher = ProfileRefresher(peers: peers, client: server.client)

        let first = Task { await refresher.refreshPending() }
        await fulfillment(of: [arrived], timeout: 5)
        let second = Task { await refresher.refreshPending() }
        server.release(route)
        let updated = await first.value
        _ = await second.value

        XCTAssertEqual(updated, 1)
        XCTAssertEqual(server.requests(route).count, 1)
        XCTAssertEqual(try peers.profile(aci: aci)?.name, "Mara")
    }
}
