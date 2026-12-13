import Foundation
import GRDB
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-2.9-IOS AC4: a profile edit reaches the server only as ciphertext that opens back under the account's key —
/// on a fresh registration's database and on a build-8 database upgraded in place — the avatar goes to the object
/// store with no `Authorization`, and a failed upload stays owed until a later attempt succeeds.
final class ProfileManagerTests: XCTestCase {
    private static let putProfile = "PUT /v1/profile"
    /// MSGR-33.7-IOS: these tests are about the name, about and avatar, so the setting is "unreadable" (nil) and the
    /// screenshot flag stays out of every body here; `ProfileManagerFlagsTests` covers the flag on the same fixture.
    private static let noFlag: @Sendable () -> Bool? = { nil }

    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// A fresh registration's database.
    private func freshDatabase() throws -> MsgrDatabase {
        try ProtocolFixture.party(in: XCTUnwrap(directory)).database
    }

    /// A build-8 database (encrypted, migrated only to v8, with a message in it) opened by the production path.
    private func upgradedDatabase() throws -> MsgrDatabase {
        let url = try XCTUnwrap(directory).appendingPathComponent("v8.sqlite")
        let keychain = InMemoryKeychain()
        let key = Data(repeating: 0x5A, count: MsgrDatabase.keyLength)
        try keychain.set(key, for: .dbKey)
        var configuration = Configuration()
        configuration.prepareDatabase { db in try MsgrDatabase.applyKey(key, to: db) }
        let queue = try DatabaseQueue(path: url.path, configuration: configuration)
        try MsgrMigrations.migrator.migrate(queue, upTo: "v8_identity_change")
        try queue.write { db in
            try db.execute(sql: """
            INSERT INTO conversations (id, kind, recipient_aci) VALUES ('c', 'direct', 'aa');
            INSERT INTO messages (id, conversation_id, timestamp, body, kind) VALUES ('m', 'c', 1, 'old', 'text');
            """)
        }
        try queue.close()
        return try MsgrDatabase.open(at: url, keychain: keychain)
    }

    private func sentProfile(_ server: RouteStubURLProtocol.Server) throws -> (json: [String: Any], body: Data) {
        let body = try XCTUnwrap(server.requests(Self.putProfile).last?.httpBody)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        return (json, body)
    }

    func testTheProfileLeavesOnlyAsCiphertextThatOpensUnderTheKeyOnFreshAndUpgradedDatabases() async throws {
        for database in try [freshDatabase(), upgradedDatabase()] {
            let profiles = ProfileStore(database: database)
            let key = try profiles.ensureLocalProfileKey()
            let server = ProtocolFixture.server()
            server.on(Self.putProfile, ProtocolFixture.accepted)
            let manager = ProfileManager(profiles: profiles, client: server.client, screenshotsAllowed: Self.noFlag)

            try await manager.save(
                name: ProfileName("Mara Lindqvist"),
                about: XCTUnwrap(ProfileAbout("On a train")),
                avatar: nil
            )

            let (json, body) = try sentProfile(server)
            XCTAssertEqual(Set(json.keys), ["nameCiphertext", "aboutCiphertext"], "only ciphertext fields")
            XCTAssertNil(body.range(of: Data("Mara".utf8)), "the plaintext name reached the server")
            XCTAssertNil(body.range(of: Data("train".utf8)))
            XCTAssertNil(body.range(of: Data(key.base64EncodedString().utf8)), "the profile key reached the server")
            let request = try MsgrWire.makeDecoder().decode(ProfileWriteRequest.self, from: body)
            XCTAssertEqual(
                try ProfileCipher.openText(request.nameCiphertext, field: .name, profileKey: key),
                "Mara Lindqvist"
            )
            XCTAssertEqual(
                try ProfileCipher.openText(request.aboutCiphertext, field: .about, profileKey: key),
                "On a train"
            )
            XCTAssertThrowsError(try ProfileCipher.openText(
                request.nameCiphertext,
                field: .name,
                profileKey: Data(repeating: 0x01, count: 32)
            ), "a keyless peer opened the profile")
            XCTAssertFalse(try XCTUnwrap(try profiles.localProfile()).needsUpload)
            XCTAssertNotNil(server.requests(Self.putProfile).last?.value(forHTTPHeaderField: "Authorization"))
        }
    }

    func testTheAvatarIsSealedAndPutToThePresignedURLWithItsHeadersAndNoAuthorization() async throws {
        let profiles = try ProfileStore(database: freshDatabase())
        let key = try profiles.ensureLocalProfileKey()
        let server = ProtocolFixture.server()
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0]) + Data(repeating: 0x42, count: 400)
        let sealedLength = jpeg.count + ProfileCipher.overhead
        server.on("POST /v1/profile/avatar/upload-url", .json(200, """
        {"avatarKey":"avatars/x/abc","uploadUrl":"https://\(server.host)/bucket/abc?X-Sig=1",\
        "uploadHeaders":{"content-length":"\(sealedLength)"}}
        """))
        server.on("PUT /bucket/abc", RouteResponse(status: 200, body: Data()))
        server.on(Self.putProfile, ProtocolFixture.accepted)

        try await ProfileManager(profiles: profiles, client: server.client, screenshotsAllowed: Self.noFlag)
            .save(name: ProfileName("Mara"), about: .empty, avatar: jpeg)

        let uploadURL = try XCTUnwrap(server.requests("POST /v1/profile/avatar/upload-url").first?.httpBody)
        XCTAssertEqual(String(data: uploadURL, encoding: .utf8), #"{"contentLength":\#(sealedLength)}"#)
        let put = try XCTUnwrap(server.requests("PUT /bucket/abc").first)
        XCTAssertNil(put.value(forHTTPHeaderField: "Authorization"), "the device credential reached the object store")
        XCTAssertEqual(put.value(forHTTPHeaderField: "content-length"), "\(sealedLength)")
        XCTAssertEqual(try ProfileCipher.openAvatar(XCTUnwrap(put.httpBody), profileKey: key), jpeg)
        XCTAssertNil(put.httpBody?.range(of: jpeg.suffix(64)), "the avatar left in the clear")
        XCTAssertEqual(try sentProfile(server).json["avatarKey"] as? String, "avatars/x/abc")
        XCTAssertEqual(try profiles.localProfile()?.avatarKey, "avatars/x/abc")

        // A later save that keeps the picture re-sends its key without uploading it again.
        try await ProfileManager(profiles: profiles, client: server.client, screenshotsAllowed: Self.noFlag)
            .save(name: ProfileName("Mara L"), about: .empty, avatar: jpeg)
        XCTAssertEqual(server.requests("PUT /bucket/abc").count, 1)
        XCTAssertEqual(try sentProfile(server).json["avatarKey"] as? String, "avatars/x/abc")
    }

    func testAFailedUploadStaysOwedAndALaterAttemptSendsIt() async throws {
        let profiles = try ProfileStore(database: freshDatabase())
        try profiles.ensureLocalProfileKey()
        let server = ProtocolFixture.server()
        server.on(Self.putProfile, RouteResponse(status: 503), ProtocolFixture.accepted)
        let manager = ProfileManager(profiles: profiles, client: server.client, screenshotsAllowed: Self.noFlag)

        do {
            try await manager.save(name: ProfileName("Mara"), about: .empty, avatar: nil)
            XCTFail("a 503 was reported as saved")
        } catch {
            XCTAssertEqual(error, .request(.http(status: 503, body: Data("{}".utf8))))
        }
        XCTAssertEqual(try profiles.localProfile()?.name, "Mara", "the edit is kept locally")
        XCTAssertTrue(try XCTUnwrap(try profiles.localProfile()).needsUpload)

        let uploaded = try await manager.uploadIfNeeded()
        XCTAssertTrue(uploaded)
        XCTAssertFalse(try XCTUnwrap(try profiles.localProfile()).needsUpload)
        let again = try await manager.uploadIfNeeded()
        XCTAssertFalse(again, "nothing owed, nothing sent")
        XCTAssertEqual(server.requests(Self.putProfile).count, 2)
    }

    func testAnOversizeAvatarIsRefusedBeforeAnythingIsStored() async throws {
        let profiles = try ProfileStore(database: freshDatabase())
        try profiles.ensureLocalProfileKey()
        let server = ProtocolFixture.server()
        let manager = ProfileManager(profiles: profiles, client: server.client, screenshotsAllowed: Self.noFlag)

        do {
            try await manager.save(name: nil, about: .empty, avatar: Data(count: ProfileCipher.maxAvatarCiphertext))
            XCTFail("an oversize avatar was accepted")
        } catch {
            XCTAssertEqual(error, .tooLarge)
        }
        XCTAssertFalse(try XCTUnwrap(try profiles.localProfile()).needsUpload)
        XCTAssertTrue(server.requests.isEmpty)
    }
}
