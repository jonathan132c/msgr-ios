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
            updatedAt: "v1",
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

/// MSGR-2.15-IOS: the avatar follows the server's opaque `updatedAt` token. An unchanged token costs no object-store
/// GET; a changed one always replaces the stored JPEG on this fetch. A failed DOWNLOAD and a failed DECRYPT are kept
/// apart: each keeps the previous avatar, and neither records the new token, so the next fetch tries again.
final class ProfileRefresherAvatarTests: XCTestCase {
    private var directory: URL?
    private static let key = Data(repeating: 0x2A, count: 32)
    private static let first = Data("first-avatar-jpeg".utf8)
    private static let second = Data("second-avatar-jpeg".utf8)

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private struct World {
        let peers: PeerProfileStore
        let server: RouteStubURLProtocol.Server
        let refresher: ProfileRefresher
        let clock: Locked<Date>
        let aci: String
        var profileRoute: String {
            "GET /v1/profile/\(aci)"
        }
    }

    private func world() throws -> World {
        let party = try ProtocolFixture.party(in: XCTUnwrap(directory))
        let peers = PeerProfileStore(database: party.database)
        let aci = UUID().uuidString.lowercased()
        try peers.learnProfileKey(aci: aci, key: Self.key)
        let server = ProtocolFixture.server()
        let clock = Locked(Date(timeIntervalSince1970: 1_800_000_000))
        let refresher = ProfileRefresher(peers: peers, client: server.client, clock: PreKeyClock { clock.value })
        return World(peers: peers, server: server, refresher: refresher, clock: clock, aci: aci)
    }

    /// The `GET /profile/{aci}` answer at `version`, whose avatar lives at `/objects/<object>` on the stub host.
    private func profile(_ world: World, version: String, object: String?) throws -> RouteResponse {
        let response = try ProfileResponse(
            nameCiphertext: ProfileCipher.sealText("Mara", field: .name, profileKey: Self.key),
            aboutCiphertext: ProfileCipher.sealText("", field: .about, profileKey: Self.key),
            identityKey: "BQ==",
            updatedAt: version,
            avatarUrl: object.map { "https://\(world.server.host)/objects/\($0)" }
        )
        return try RouteResponse(status: 200, body: MsgrWire.makeEncoder().encode(response))
    }

    private func sealed(_ jpeg: Data, key: Data = key) throws -> RouteResponse {
        try RouteResponse(status: 200, body: ProfileCipher.sealAvatar(jpeg, profileKey: key))
    }

    /// Moves the injected clock a second on, then fetches once (an explicit refresh, so staleness never skips it).
    private func fetch(_ world: World) async -> ProfileRefreshOutcome {
        world.clock.mutate { $0 = $0.addingTimeInterval(1) }
        return await world.refresher.refresh(aci: world.aci, ifOlderThan: .zero)
    }

    /// Red before MSGR-2.15-IOS: every fetch downloaded the avatar again.
    func testAnUnchangedVersionTokenIssuesNoAvatarDownload() async throws {
        let world = try world()
        try world.server.on(world.profileRoute, profile(world, version: "tok-1", object: "a1"))
        try world.server.on("GET /objects/a1", sealed(Self.first))

        let firstOutcome = await fetch(world)
        XCTAssertEqual(firstOutcome, .updated)
        XCTAssertEqual(try world.peers.profile(aci: world.aci)?.avatar, Self.first)
        XCTAssertEqual(try world.peers.profile(aci: world.aci)?.profileVersion, "tok-1")
        let secondOutcome = await fetch(world)

        XCTAssertEqual(secondOutcome, .updated)
        XCTAssertEqual(world.server.requests(world.profileRoute).count, 2, "the profile itself is fetched each time")
        XCTAssertEqual(world.server.requests("GET /objects/a1").count, 1, "an unchanged profile re-downloaded")
        XCTAssertEqual(try world.peers.profile(aci: world.aci)?.avatar, Self.first)
    }

    func testAChangedVersionTokenReplacesTheStoredAvatarOnThatFetch() async throws {
        let world = try world()
        try world.server.on(
            world.profileRoute,
            profile(world, version: "tok-1", object: "a1"),
            profile(world, version: "tok-2", object: "a2")
        )
        try world.server.on("GET /objects/a1", sealed(Self.first))
        try world.server.on("GET /objects/a2", sealed(Self.second))

        _ = await fetch(world)
        XCTAssertEqual(try world.peers.profile(aci: world.aci)?.avatar, Self.first)
        let outcome = await fetch(world)

        XCTAssertEqual(outcome, .updated)
        XCTAssertEqual(world.server.requests("GET /objects/a2").count, 1)
        XCTAssertEqual(try world.peers.profile(aci: world.aci)?.avatar, Self.second, "the old picture was kept")
        XCTAssertEqual(try world.peers.profile(aci: world.aci)?.profileVersion, "tok-2")
    }

    func testARemovedAvatarClearsTheStoredOne() async throws {
        let world = try world()
        try world.server.on(
            world.profileRoute,
            profile(world, version: "tok-1", object: "a1"),
            profile(world, version: "tok-2", object: nil)
        )
        try world.server.on("GET /objects/a1", sealed(Self.first))

        _ = await fetch(world)
        _ = await fetch(world)

        XCTAssertNil(try world.peers.profile(aci: world.aci)?.avatar)
        XCTAssertEqual(try world.peers.profile(aci: world.aci)?.profileVersion, "tok-2")
    }

    /// Download failure: the object store never answers.
    func testAFailedDownloadKeepsThePreviousAvatarAndRetriesOnTheNextFetch() async throws {
        let world = try world()
        try world.server.on(
            world.profileRoute,
            profile(world, version: "tok-1", object: "a1"),
            profile(world, version: "tok-2", object: "a2")
        )
        try world.server.on("GET /objects/a1", sealed(Self.first))
        try world.server.on("GET /objects/a2", .transportFailure, sealed(Self.second))

        _ = await fetch(world)
        _ = await fetch(world)
        XCTAssertEqual(try world.peers.profile(aci: world.aci)?.avatar, Self.first, "a failed download lost it")
        XCTAssertEqual(try world.peers.profile(aci: world.aci)?.profileVersion, "tok-1", "the new token was recorded")

        _ = await fetch(world)
        XCTAssertEqual(world.server.requests("GET /objects/a2").count, 2, "the download was not retried")
        XCTAssertEqual(try world.peers.profile(aci: world.aci)?.avatar, Self.second)
    }

    /// Decrypt failure: the object store answers, but with a blob sealed under a key this device does not hold.
    func testAnAvatarThatDoesNotOpenUnderTheHeldKeyKeepsThePreviousAvatar() async throws {
        let world = try world()
        try world.server.on(
            world.profileRoute,
            profile(world, version: "tok-1", object: "a1"),
            profile(world, version: "tok-2", object: "a2")
        )
        try world.server.on("GET /objects/a1", sealed(Self.first))
        try world.server.on("GET /objects/a2", sealed(Self.second, key: Data(repeating: 0x55, count: 32)))

        _ = await fetch(world)
        let outcome = await fetch(world)

        XCTAssertEqual(outcome, .updated, "the name still decrypted")
        XCTAssertEqual(world.server.requests("GET /objects/a2").count, 1, "the blob was downloaded")
        XCTAssertEqual(try world.peers.profile(aci: world.aci)?.avatar, Self.first, "an undecryptable blob replaced it")
        XCTAssertEqual(try world.peers.profile(aci: world.aci)?.profileVersion, "tok-1")
    }
}
