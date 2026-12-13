import Foundation
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-33.7-IOS AC2: the primary device (deviceId 1) publishes its Block screenshots setting as a sealed
/// `flagsCiphertext` in `PUT /v1/profile` — at launch and whenever the setting changes — and a linked device (an iPad,
/// deviceId >= 2) never writes it: its bodies have NO such key, so the relay keeps the phone's value.
final class ProfileManagerFlagsTests: XCTestCase {
    private static let putProfile = "PUT /v1/profile"
    private static let linked = DeviceCredential(
        aci: ProtocolFixture.credential.aci,
        deviceId: 2,
        password: "pw"
    )

    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private struct World {
        let profiles: ProfileStore
        let key: Data
        let server: RouteStubURLProtocol.Server
        /// What the reader answers: the setting `!blockScreenshots`, nil while unreadable.
        let setting: Locked<Bool?>
        let manager: ProfileManager
    }

    private func world(credential: DeviceCredential = ProtocolFixture.credential, setting: Bool?) throws -> World {
        let profiles = try ProfileStore(database: ProtocolFixture.party(in: XCTUnwrap(directory)).database)
        let key = try profiles.ensureLocalProfileKey()
        let server = RouteStubURLProtocol.makeServer(credential: credential)
        server.on(Self.putProfile, ProtocolFixture.accepted)
        let box = Locked<Bool?>(setting)
        let manager = ProfileManager(profiles: profiles, client: server.client, screenshotsAllowed: { box.value })
        return World(profiles: profiles, key: key, server: server, setting: box, manager: manager)
    }

    private typealias SentBody = (json: [String: Any], request: ProfileWriteRequest)

    private func sent(_ world: World, at index: Int = -1) throws -> SentBody {
        let requests = world.server.requests(Self.putProfile)
        let put = try XCTUnwrap(index < 0 ? requests.last : requests[index]).httpBody
        let body = try XCTUnwrap(put)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        return try (json, MsgrWire.makeDecoder().decode(ProfileWriteRequest.self, from: body))
    }

    private func flag(_ world: World, at index: Int = -1) throws -> Bool? {
        let request = try sent(world, at: index).request
        return try request.flagsCiphertext.flatMap { ProfileCipher.openFlags($0, profileKey: world.key) }
    }

    // MARK: - Primary

    /// Clause 2a: Block screenshots off on the primary: the launch publish carries a flag that opens to true, alongside
    /// the stored name and about; nothing else is touched.
    func testThePrimaryPublishesAFlagThatOpensToTrueWhenScreenshotsAreAllowed() async throws {
        let world = try world(setting: true)

        let uploaded = try await world.manager.uploadIfNeeded()

        XCTAssertTrue(uploaded)
        XCTAssertEqual(world.server.requests(Self.putProfile).count, 1)
        XCTAssertEqual(try flag(world), true)
        let request = try sent(world).request
        XCTAssertEqual(try ProfileCipher.openText(request.nameCiphertext, field: .name, profileKey: world.key), "")
        XCTAssertEqual(try ProfileCipher.openText(request.aboutCiphertext, field: .about, profileKey: world.key), "")
        XCTAssertFalse(try XCTUnwrap(try world.profiles.localProfile()).needsUpload, "a flag-only PUT owes no save")
        XCTAssertNotNil(world.server.requests(Self.putProfile).last?.value(forHTTPHeaderField: "Authorization"))
    }

    /// Clause 2b: switching Block screenshots on sends exactly one more PUT, whose flag opens to false.
    func testSwitchingTheSettingPublishesExactlyOneMorePutThatOpensToFalse() async throws {
        let world = try world(setting: true)
        _ = try await world.manager.uploadIfNeeded()
        XCTAssertEqual(try flag(world), true)

        world.setting.mutate { $0 = false }
        let uploaded = try await world.manager.screenshotSettingChanged()

        XCTAssertTrue(uploaded)
        XCTAssertEqual(world.server.requests(Self.putProfile).count, 2)
        XCTAssertEqual(try flag(world), false)
        world.setting.mutate { $0 = true }
        _ = try await world.manager.screenshotSettingChanged()
        XCTAssertEqual(world.server.requests(Self.putProfile).count, 3)
        XCTAssertEqual(try flag(world), true)
    }

    /// Nothing owed, nothing sent: after the launch publish a second `uploadIfNeeded` makes no request.
    func testAPublishedFlagIsNotSentAgainUntilTheSettingChanges() async throws {
        let world = try world(setting: false)
        _ = try await world.manager.uploadIfNeeded()
        XCTAssertEqual(try flag(world), false)

        let again = try await world.manager.uploadIfNeeded()

        XCTAssertFalse(again)
        XCTAssertEqual(world.server.requests(Self.putProfile).count, 1)
    }

    /// A save on the primary carries the flag in the same PUT (one request) and leaves nothing owed.
    func testASaveOnThePrimaryCarriesTheFlagInTheSamePut() async throws {
        let world = try world(setting: true)

        try await world.manager.save(name: ProfileName("Mara"), about: .empty, avatar: nil)

        XCTAssertEqual(world.server.requests(Self.putProfile).count, 1)
        XCTAssertEqual(try flag(world), true)
        let again = try await world.manager.uploadIfNeeded()
        XCTAssertFalse(again)
    }

    // MARK: - Linked device

    /// Clause 2c: a linked device (deviceId 2) never writes the flag. The setting changing makes no request, and a
    /// profile save sends a body whose key set is exactly the two text ciphertexts — the key is ABSENT, not null.
    func testALinkedDeviceNeverSendsAFlagCiphertext() async throws {
        let world = try world(credential: Self.linked, setting: true)

        let changed = try await world.manager.screenshotSettingChanged()
        let launch = try await world.manager.uploadIfNeeded()
        XCTAssertFalse(changed)
        XCTAssertFalse(launch)
        XCTAssertTrue(world.server.requests.isEmpty, "a linked device sent a request for the flag alone")

        try await world.manager.save(name: ProfileName("Mara"), about: .empty, avatar: nil)

        XCTAssertEqual(world.server.requests(Self.putProfile).count, 1)
        let body = try sent(world)
        XCTAssertEqual(Set(body.json.keys), ["nameCiphertext", "aboutCiphertext"])
        XCTAssertNil(body.request.flagsCiphertext)
    }

    /// The primary is read from the credential that authorizes the PUT: deviceId 1 only.
    func testOnlyDeviceIdOneIsThePrimary() async throws {
        let profiles = try ProfileStore(database: ProtocolFixture.party(in: XCTUnwrap(directory)).database)
        try profiles.ensureLocalProfileKey()
        for deviceId in [2, 3, 7] {
            let credential = DeviceCredential(aci: ProtocolFixture.credential.aci, deviceId: deviceId, password: "pw")
            let server = RouteStubURLProtocol.makeServer(credential: credential)
            server.on(Self.putProfile, ProtocolFixture.accepted)
            let manager = ProfileManager(profiles: profiles, client: server.client, screenshotsAllowed: { true })
            let changed = try await manager.screenshotSettingChanged()
            XCTAssertFalse(changed, "deviceId \(deviceId)")
            XCTAssertTrue(server.requests.isEmpty, "deviceId \(deviceId)")
        }
        let none = ProfileManager(
            profiles: profiles,
            client: RouteStubURLProtocol.makeServer(credential: nil).client,
            screenshotsAllowed: { true }
        )
        let changed = try await none.screenshotSettingChanged()
        XCTAssertFalse(changed, "no credential is not the primary")
    }

    // MARK: - Boundaries

    /// An unreadable setting omits the key and keeps the flag owed: once the setting can be read the next
    /// `uploadIfNeeded` publishes it.
    func testAnUnreadableSettingOmitsTheKeyAndKeepsTheFlagOwed() async throws {
        let world = try world(setting: nil)

        let first = try await world.manager.uploadIfNeeded()
        XCTAssertFalse(first)
        XCTAssertTrue(world.server.requests.isEmpty)
        try await world.manager.save(name: ProfileName("Mara"), about: .empty, avatar: nil)
        XCTAssertNil(try sent(world).request.flagsCiphertext, "an unreadable setting was published")
        XCTAssertFalse(try sent(world).json.keys.contains("flagsCiphertext"))

        world.setting.mutate { $0 = true }
        let later = try await world.manager.uploadIfNeeded()

        XCTAssertTrue(later, "the flag stayed owed")
        XCTAssertEqual(try flag(world), true)
    }

    /// A failed PUT leaves the flag owed: the next `uploadIfNeeded` resends it.
    func testAFailedPutLeavesTheFlagOwedAndTheNextAttemptResendsIt() async throws {
        let world = try world(setting: true)
        world.server.replace(Self.putProfile, RouteResponse(status: 503), ProtocolFixture.accepted)

        do {
            _ = try await world.manager.uploadIfNeeded()
            XCTFail("a 503 was reported as published")
        } catch {
            XCTAssertEqual(error, .request(.http(status: 503, body: Data("{}".utf8))))
        }
        let retried = try await world.manager.uploadIfNeeded()

        XCTAssertTrue(retried)
        XCTAssertEqual(world.server.requests(Self.putProfile).count, 2)
        XCTAssertEqual(try flag(world), true)
    }

    /// A flag-only PUT re-sends the stored avatar key: it never uploads the picture again and does not change
    /// `needs_upload`.
    func testAFlagOnlyPutNeverUploadsTheAvatarAgain() async throws {
        let world = try world(setting: nil)
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0]) + Data(repeating: 0x42, count: 64)
        world.server.on("POST /v1/profile/avatar/upload-url", .json(200, """
        {"avatarKey":"avatars/x/abc","uploadUrl":"https://\(world.server.host)/bucket/abc",\
        "uploadHeaders":{"content-length":"\(jpeg.count + ProfileCipher.overhead)"}}
        """))
        world.server.on("PUT /bucket/abc", RouteResponse(status: 200, body: Data()))
        try await world.manager.save(name: ProfileName("Mara"), about: .empty, avatar: jpeg)
        XCTAssertEqual(world.server.requests("POST /v1/profile/avatar/upload-url").count, 1)

        world.setting.mutate { $0 = true }
        let uploaded = try await world.manager.uploadIfNeeded()

        XCTAssertTrue(uploaded)
        XCTAssertEqual(world.server.requests("POST /v1/profile/avatar/upload-url").count, 1, "the avatar was requested")
        XCTAssertEqual(world.server.requests("PUT /bucket/abc").count, 1, "the avatar was uploaded again")
        XCTAssertEqual(try sent(world).request.avatarKey, "avatars/x/abc")
        XCTAssertEqual(try flag(world), true)
        XCTAssertEqual(try world.profiles.localProfile()?.avatarKey, "avatars/x/abc")
        XCTAssertFalse(try XCTUnwrap(try world.profiles.localProfile()).needsUpload)
    }

    /// A setting change that arrives while an earlier publish is in flight keeps the flag owed: the earlier PUT's 2xx
    /// must not clear what the newer, failed PUT still owes. Red without `flagEpoch`: the third call sends nothing.
    func testAChangeDuringAnInFlightPublishStaysOwedWhenItsOwnPutFails() async throws {
        let world = try world(setting: true)
        world.server.replace(
            Self.putProfile,
            ProtocolFixture.accepted,
            RouteResponse(status: 503),
            ProtocolFixture.accepted
        )
        let arrived = expectation(description: "the first PUT is in flight")
        world.server.hold(Self.putProfile) { arrived.fulfill() }
        let manager = world.manager

        let first = Task { try await manager.uploadIfNeeded() }
        await fulfillment(of: [arrived], timeout: 10)
        world.setting.mutate { $0 = false }
        do {
            _ = try await manager.screenshotSettingChanged()
            XCTFail("the second PUT's 503 was reported as published")
        } catch {
            XCTAssertEqual(error, .request(.http(status: 503, body: Data("{}".utf8))))
        }
        world.server.release(Self.putProfile)
        _ = try await first.value

        let third = try await manager.uploadIfNeeded()

        XCTAssertTrue(third, "the failed newer publish was forgotten")
        XCTAssertEqual(world.server.requests(Self.putProfile).count, 3)
        XCTAssertEqual(try flag(world, at: 0), true)
        XCTAssertEqual(try flag(world, at: 2), false, "the resend carries the current setting")
    }
}
