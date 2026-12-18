import Foundation
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-33.7-IOS AC3 (data leg): the stored flag is true ONLY when the peer's `flagsCiphertext` authenticates under the
/// shared profile key and opens to `screenshotsAllowed: true`. Absent, unreadable (tampered, another key, another
/// field) and false all store false, a later fetch without the field clears an earlier true, and a 404 /
/// undecryptable answer resets it.
final class ProfileRefresherFlagsTests: XCTestCase {
    private static let key = Data(repeating: 0x2A, count: 32)
    private static let otherKey = Data(repeating: 0x33, count: 32)
    private static let notFound = #"{"error":{"code":"NOT_FOUND","message":"m","requestId":"r"}}"#
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func answer(flags: String?, name: String? = nil, version: String) throws -> RouteResponse {
        let response = try ProfileResponse(
            nameCiphertext: name ?? ProfileCipher.sealText("Mara", field: .name, profileKey: Self.key),
            aboutCiphertext: ProfileCipher.sealText("", field: .about, profileKey: Self.key),
            identityKey: "BQ==",
            updatedAt: version,
            avatarUrl: nil,
            flagsCiphertext: flags
        )
        return try RouteResponse(status: 200, body: MsgrWire.makeEncoder().encode(response))
    }

    private func seal(_ allowed: Bool, key: Data = key) throws -> String {
        try ProfileCipher.sealFlags(screenshotsAllowed: allowed, profileKey: key)
    }

    /// Scripts `responses` for one peer, fetches it once per response (an explicit refresh each, the injected clock a
    /// second on, so staleness never skips one) and returns the stored flag after each fetch. A queued stub repeats its
    /// LAST response, so every answer is queued before the first fetch.
    private func storedFlags(after responses: [RouteResponse]) async throws -> [Bool] {
        let party = try ProtocolFixture.party(in: XCTUnwrap(directory))
        let peers = PeerProfileStore(database: party.database)
        let aci = UUID().uuidString.lowercased()
        try peers.learnProfileKey(aci: aci, key: Self.key)
        let server = ProtocolFixture.server()
        for response in responses {
            server.on("GET /v1/profile/\(aci)", response)
        }
        let clock = Locked(Date(timeIntervalSince1970: 1_800_000_000))
        let refresher = ProfileRefresher(peers: peers, client: server.client, clock: PreKeyClock { clock.value })
        var flags: [Bool] = []
        for _ in responses {
            clock.mutate { $0 = $0.addingTimeInterval(1) }
            _ = await refresher.refresh(aci: aci, ifOlderThan: .zero)
            try flags.append(XCTUnwrap(peers.profile(aci: aci)).screenshotsAllowed)
        }
        return flags
    }

    func testATrueFlagIsStoredAndEveryOtherStateStoresFalse() async throws {
        var tampered = try XCTUnwrap(Data(base64Encoded: seal(true)))
        tampered[tampered.count - 1] ^= 0x01
        let flags = try await storedFlags(after: [
            answer(flags: nil, version: "v1"),
            answer(flags: seal(true), version: "v2"),
            answer(flags: nil, version: "v3"),
            answer(flags: seal(true), version: "v4"),
            answer(flags: seal(false), version: "v5"),
            answer(flags: seal(true), version: "v6"),
            answer(flags: tampered.base64EncodedString(), version: "v7"),
            answer(flags: seal(true), version: "v8"),
            answer(flags: seal(true, key: Self.otherKey), version: "v9"),
            answer(flags: seal(true), version: "v10"),
            answer(flags: ProfileCipher.sealText("Mara", field: .name, profileKey: Self.key), version: "v11"),
            answer(flags: seal(true), version: "v12"),
            answer(flags: "not base64!", version: "v13"),
        ])
        XCTAssertEqual(flags, [
            false, // absent
            true, // an authentic true
            false, // a later fetch without the field clears an earlier true
            true,
            false, // an authentic false
            true,
            false, // a flipped tag byte
            true,
            false, // sealed under another key
            true,
            false, // another field's ciphertext
            true,
            false, // not base64
        ])
    }

    func testAnUndecryptableNameOrAMissingProfileResetsATrueFlag() async throws {
        let foreignName = try ProfileCipher.sealText("X", field: .name, profileKey: Self.otherKey)
        let flags = try await storedFlags(after: [
            answer(flags: seal(true), version: "v1"),
            answer(flags: seal(true), name: foreignName, version: "v2"),
            answer(flags: seal(true), version: "v3"),
            RouteResponse(status: 404, body: Data(Self.notFound.utf8)),
        ])
        XCTAssertEqual(flags, [true, false, true, false], "an undecryptable name and a 404 reset the flag")
    }

    func testATransientFailureKeepsTheStoredFlag() async throws {
        let flags = try await storedFlags(after: [
            answer(flags: seal(true), version: "v1"),
            RouteResponse.transportFailure,
        ])
        XCTAssertEqual(flags, [true, true], "a transient failure writes nothing")
    }
}
