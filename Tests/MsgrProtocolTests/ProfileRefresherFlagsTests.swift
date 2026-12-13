import CryptoKit
import Foundation
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-33.7-IOS: the refresher opens each peer's `flagsCiphertext` with the peer's profile key and stores whether it
/// opened to exactly `true`. Absent, tampered (decrypt failure) and authentic-but-non-canonical (decode failure) flags
/// store false and never fail the fetch; a transient GET failure keeps the previous flag; a 404 clears it; a failed
/// avatar download neither changes the flag nor is changed by it.
final class ProfileRefresherFlagsTests: XCTestCase {
    private var directory: URL?
    private static let key = Data(repeating: 0x2A, count: 32)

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

    /// The `GET /profile/{aci}` answer carrying `flags` verbatim (nil = the key is absent).
    private func profile(_ world: World, flags: String?, object: String? = nil) throws -> RouteResponse {
        let response = try ProfileResponse(
            nameCiphertext: ProfileCipher.sealText("Mara", field: .name, profileKey: Self.key),
            aboutCiphertext: ProfileCipher.sealText("", field: .about, profileKey: Self.key),
            identityKey: "BQ==",
            updatedAt: "v-\(flags?.count ?? 0)-\(object ?? "none")",
            avatarUrl: object.map { "https://\(world.server.host)/objects/\($0)" },
            flagsCiphertext: flags
        )
        return try RouteResponse(status: 200, body: MsgrWire.makeEncoder().encode(response))
    }

    private func flags(_ allowed: Bool) throws -> String {
        try ProfileCipher.sealFlags(screenshotsAllowed: allowed, profileKey: Self.key)
    }

    /// An authentic seal under the flags key of `plaintext` (a DECODE failure when it is not canonical).
    private func authentic(_ plaintext: Data) throws -> String {
        let fieldKey = try ProfileCipher.fieldKey(.flags, profileKey: Self.key)
        let box = try AES.GCM.seal(plaintext, using: SymmetricKey(data: fieldKey))
        return try Data([0x01] + XCTUnwrap(box.combined)).base64EncodedString()
    }

    private func fetch(_ world: World) async -> ProfileRefreshOutcome {
        world.clock.mutate { $0 = $0.addingTimeInterval(1) }
        return await world.refresher.refresh(aci: world.aci, ifOlderThan: .zero)
    }

    private func stored(_ world: World) throws -> PeerProfile {
        try XCTUnwrap(world.peers.profile(aci: world.aci))
    }

    func testATrueFlagIsStoredAndAFalseOneReplacesIt() async throws {
        let world = try world()
        try world.server.on(
            world.profileRoute,
            profile(world, flags: flags(true)),
            profile(world, flags: flags(false))
        )

        let first = await fetch(world)
        XCTAssertEqual(first, .updated)
        XCTAssertTrue(try stored(world).screenshotsAllowed)
        XCTAssertEqual(try stored(world).name, "Mara", "the flag never displaces the name")

        let second = await fetch(world)
        XCTAssertEqual(second, .updated)
        XCTAssertFalse(try stored(world).screenshotsAllowed)
    }

    func testAnAbsentFlagStoresNoneAndStillStoresTheProfile() async throws {
        let world = try world()
        try world.server.on(world.profileRoute, profile(world, flags: flags(true)), profile(world, flags: nil))

        _ = await fetch(world)
        XCTAssertTrue(try stored(world).screenshotsAllowed)
        let outcome = await fetch(world)

        XCTAssertEqual(outcome, .updated, "an absent flag is not a failure")
        XCTAssertFalse(try stored(world).screenshotsAllowed, "a profile with no flag cannot keep a stale true")
        XCTAssertEqual(try stored(world).name, "Mara")
    }

    /// DECRYPT failure: a tampered flags value is no flag, and the name and about are still stored.
    func testATamperedFlagStoresNoneAndKeepsTheRestOfTheProfile() async throws {
        let world = try world()
        var bytes = try XCTUnwrap(Data(base64Encoded: flags(true)))
        bytes[bytes.count - 1] ^= 0x01
        try world.server.on(world.profileRoute, profile(world, flags: bytes.base64EncodedString()))

        let outcome = await fetch(world)

        XCTAssertEqual(outcome, .updated)
        XCTAssertFalse(try stored(world).screenshotsAllowed)
        XCTAssertEqual(try stored(world).name, "Mara")
    }

    /// DECODE failure: an authentic seal whose plaintext is not a canonical literal is no flag either.
    func testAnAuthenticButNonCanonicalFlagStoresNoneAndKeepsTheRestOfTheProfile() async throws {
        let world = try world()
        var plaintext = Data(#"{"screenshotsAllowed":1}"#.utf8)
        plaintext.append(Data(count: 32 - plaintext.count))
        try world.server.on(world.profileRoute, profile(world, flags: authentic(plaintext)))

        let outcome = await fetch(world)

        XCTAssertEqual(outcome, .updated)
        XCTAssertFalse(try stored(world).screenshotsAllowed)
        XCTAssertEqual(try stored(world).name, "Mara")
    }

    /// A flag sealed under another key (a different account's, or a stale key) is no flag.
    func testAFlagSealedUnderAnotherKeyStoresNone() async throws {
        let world = try world()
        let otherKey = Data(repeating: 0x55, count: 32)
        let foreign = try ProfileCipher.sealFlags(screenshotsAllowed: true, profileKey: otherKey)
        try world.server.on(world.profileRoute, profile(world, flags: foreign))

        _ = await fetch(world)

        XCTAssertFalse(try stored(world).screenshotsAllowed)
    }

    /// A transient failure (the "download" side of the request) keeps the previously stored flag; a 404 clears it.
    func testATransientFailureKeepsThePreviousFlagAndANotFoundClearsIt() async throws {
        let world = try world()
        try world.server.on(
            world.profileRoute,
            profile(world, flags: flags(true)),
            RouteResponse.transportFailure,
            .json(404, #"{"error":{"code":"NOT_FOUND","message":"m","requestId":"r"}}"#)
        )

        _ = await fetch(world)
        XCTAssertTrue(try stored(world).screenshotsAllowed)

        let failed = await fetch(world)
        XCTAssertEqual(failed, .failed)
        XCTAssertTrue(try stored(world).screenshotsAllowed, "a transient failure cleared the flag")

        let missing = await fetch(world)
        XCTAssertEqual(missing, .noProfile)
        XCTAssertFalse(try stored(world).screenshotsAllowed, "a 404 left a warning for a profile that is gone")
    }

    /// A failed avatar download keeps the previous picture AND does not touch the flag the same response carried.
    func testAFailedAvatarDownloadDoesNotChangeTheFlag() async throws {
        let world = try world()
        try world.server.on(world.profileRoute, profile(world, flags: flags(true), object: "a1"))
        world.server.on("GET /objects/a1", RouteResponse(status: 503, body: Data()))

        let outcome = await fetch(world)

        XCTAssertEqual(outcome, .updated)
        XCTAssertNil(try stored(world).avatar, "no picture could be downloaded")
        XCTAssertTrue(try stored(world).screenshotsAllowed, "the flag does not depend on the avatar")
    }
}
