import Foundation
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-33.7-IOS AC2: the primary device publishes its Block screenshots setting as `flagsCiphertext` (allowed = the
/// setting is OFF), only when it changed; a linked device never sends the field. A fake relay records each
/// `PUT /v1/profile` body.
final class ProfileManagerFlagsTests: XCTestCase {
    private static let putProfile = "PUT /v1/profile"

    /// The primary's Block screenshots setting, flipped by the tests.
    private final class Setting: @unchecked Sendable {
        private let lock = NSLock()
        private var blocked: Bool
        private var unreadable = false

        init(blocked: Bool) {
            self.blocked = blocked
        }

        func set(blocked value: Bool) {
            lock.lock()
            defer { lock.unlock() }
            blocked = value
        }

        func makeUnreadable() {
            lock.lock()
            defer { lock.unlock() }
            unreadable = true
        }

        func read() throws -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if unreadable {
                throw URLError(.cannotOpenFile)
            }
            return !blocked
        }
    }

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
    }

    /// `responses` are answered in order; with none, every PUT is accepted.
    private func makeWorld(_ responses: [RouteResponse] = []) throws -> World {
        let profiles = try ProfileStore(database: ProtocolFixture.party(in: XCTUnwrap(directory)).database)
        let key = try profiles.ensureLocalProfileKey()
        let server = ProtocolFixture.server()
        for response in responses.isEmpty ? Array(repeating: ProtocolFixture.accepted, count: 8) : responses {
            server.on(Self.putProfile, response)
        }
        return World(profiles: profiles, key: key, server: server)
    }

    private func primary(_ world: World, _ setting: Setting) -> ProfileManager {
        ProfileManager(
            profiles: world.profiles,
            client: world.server.client,
            flags: .primary(screenshotsAllowed: { try setting.read() })
        )
    }

    private func body(_ world: World, _ index: Int = -1) throws -> [String: Any] {
        let requests = world.server.requests(Self.putProfile)
        let request = try XCTUnwrap(index < 0 ? requests.last : requests[index])
        let data = try XCTUnwrap(request.httpBody)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func openedFlag(_ json: [String: Any], key: Data) -> Bool? {
        (json["flagsCiphertext"] as? String).flatMap { ProfileCipher.openFlags($0, profileKey: key) }?
            .screenshotsAllowed
    }

    private func openedName(_ json: [String: Any], key: Data) throws -> String {
        try ProfileCipher.openText(XCTUnwrap(json["nameCiphertext"] as? String), field: .name, profileKey: key)
    }

    private func save(_ manager: ProfileManager) async throws {
        try await manager.save(name: ProfileName("Mara"), about: .empty, avatar: nil)
    }

    func testPrimaryWithBlockScreenshotsOffPublishesTrue() async throws {
        let world = try makeWorld()
        try await save(primary(world, Setting(blocked: false)))

        let json = try body(world)
        XCTAssertEqual(openedFlag(json, key: world.key), true)
        XCTAssertEqual(try openedName(json, key: world.key), "Mara")
        XCTAssertNotNil(json["aboutCiphertext"])
    }

    func testPrimaryWithBlockScreenshotsOnPublishesFalse() async throws {
        let world = try makeWorld()
        try await save(primary(world, Setting(blocked: true)))
        XCTAssertEqual(try openedFlag(body(world), key: world.key), false)
    }

    func testTogglingBlockScreenshotsPublishesTheNewValueAndAnUnchangedOneIsNotResent() async throws {
        let world = try makeWorld()
        let setting = Setting(blocked: false)
        let manager = primary(world, setting)
        try await save(manager)
        XCTAssertEqual(world.server.requests(Self.putProfile).count, 1)

        let unchanged = try await manager.publishFlagsIfNeeded()
        XCTAssertFalse(unchanged)
        XCTAssertEqual(world.server.requests(Self.putProfile).count, 1, "an unchanged flag is not resent")

        setting.set(blocked: true)
        let sent = try await manager.publishFlagsIfNeeded()
        XCTAssertTrue(sent)
        XCTAssertEqual(world.server.requests(Self.putProfile).count, 2)
        let json = try body(world)
        XCTAssertEqual(openedFlag(json, key: world.key), false)
        // PUT requires the stored name and about, so the flag-only write re-seals them.
        XCTAssertEqual(try openedName(json, key: world.key), "Mara")

        let again = try await manager.publishFlagsIfNeeded()
        XCTAssertFalse(again)
        setting.set(blocked: false)
        let back = try await manager.publishFlagsIfNeeded()
        XCTAssertTrue(back)
        XCTAssertEqual(try openedFlag(body(world), key: world.key), true)
    }

    func testEveryLaunchPublishesOnceBecauseTheMemoIsInMemory() async throws {
        let world = try makeWorld()
        let setting = Setting(blocked: false)
        try await save(primary(world, setting))
        XCTAssertEqual(world.server.requests(Self.putProfile).count, 1)

        let relaunched = primary(world, setting)
        let sent = try await relaunched.publishFlagsIfNeeded()
        XCTAssertTrue(sent)
        XCTAssertEqual(world.server.requests(Self.putProfile).count, 2)
    }

    func testAFailedPublishIsRetriedUntilTheRelayAcceptsIt() async throws {
        let world = try makeWorld([ProtocolFixture.accepted, RouteResponse(status: 503), ProtocolFixture.accepted])
        let setting = Setting(blocked: false)
        let manager = primary(world, setting)
        try await save(manager)

        setting.set(blocked: true)
        do {
            try await manager.publishFlagsIfNeeded()
            XCTFail("a 503 was reported as published")
        } catch {
            XCTAssertEqual(error, .request(.http(status: 503, body: Data("{}".utf8))))
        }
        let retried = try await manager.publishFlagsIfNeeded()
        XCTAssertTrue(retried, "the memo moves only after a 2xx")
        XCTAssertEqual(world.server.requests(Self.putProfile).count, 3)
        XCTAssertEqual(try openedFlag(body(world), key: world.key), false)
    }

    /// Review round 1: the actor suspends inside the PUT, so a toggle back during it read the stale memo and sent
    /// nothing, and the first PUT's late memo write left the relay holding the setting the user had already undone.
    func testATogglePublishedWhileAPutIsInFlightReachesTheRelayLast() async throws {
        let world = try makeWorld()
        let setting = Setting(blocked: false)
        let manager = primary(world, setting)
        try await save(manager)

        let parked = expectation(description: "the Block screenshots ON publish is in flight")
        world.server.hold(Self.putProfile) { parked.fulfill() }
        setting.set(blocked: true)
        let first = Task { try await manager.publishFlagsIfNeeded() }
        await fulfillment(of: [parked], timeout: 5)

        let queued = expectation(description: "the toggle back queued behind the in-flight PUT")
        await manager.whenWriteQueued { queued.fulfill() }
        setting.set(blocked: false)
        let second = Task { try await manager.publishFlagsIfNeeded() }
        await fulfillment(of: [queued], timeout: 5)
        world.server.release(Self.putProfile)
        _ = try await first.value
        _ = try await second.value

        XCTAssertEqual(
            try openedFlag(body(world), key: world.key),
            true,
            "the relay ends on the setting the user left, not the one undone during the PUT"
        )
        XCTAssertEqual(world.server.requests(Self.putProfile).count, 3)
    }

    func testTwoConcurrentPublishesOfTheSameValueSendOnePut() async throws {
        let world = try makeWorld()
        let setting = Setting(blocked: false)
        let manager = primary(world, setting)
        try await save(manager)

        let parked = expectation(description: "the first publish is in flight")
        world.server.hold(Self.putProfile) { parked.fulfill() }
        setting.set(blocked: true)
        let first = Task { try await manager.publishFlagsIfNeeded() }
        await fulfillment(of: [parked], timeout: 5)
        let queued = expectation(description: "the second call queued behind the in-flight PUT")
        await manager.whenWriteQueued { queued.fulfill() }
        let second = Task { try await manager.publishFlagsIfNeeded() }
        await fulfillment(of: [queued], timeout: 5)
        world.server.release(Self.putProfile)
        let sent = try await [first.value, second.value]

        XCTAssertEqual(sent.count(where: \.self), 1, "one call sent the flag")
        XCTAssertEqual(world.server.requests(Self.putProfile).count, 2, "the save, then ONE flag write")
        XCTAssertEqual(try openedFlag(body(world), key: world.key), false)
    }

    func testNothingIsPublishedBeforeAProfileWasEverSaved() async throws {
        let world = try makeWorld()
        let manager = primary(world, Setting(blocked: false))
        let sent = try await manager.publishFlagsIfNeeded()
        XCTAssertFalse(sent, "no empty-name profile is created for a flag")
        XCTAssertTrue(world.server.requests(Self.putProfile).isEmpty)
    }

    func testAnUnreadableSettingLeavesTheFlagOutSoTheRelayKeepsItsValue() async throws {
        let world = try makeWorld()
        let setting = Setting(blocked: false)
        setting.makeUnreadable()
        try await save(primary(world, setting))
        XCTAssertFalse(try body(world).keys.contains("flagsCiphertext"))
        let sent = try await primary(world, setting).publishFlagsIfNeeded()
        XCTAssertFalse(sent)
    }

    func testLinkedDeviceNeverSendsFlagsCiphertext() async throws {
        let world = try makeWorld()
        let manager = ProfileManager(profiles: world.profiles, client: world.server.client, flags: .linked)
        try await save(manager)

        let json = try body(world)
        XCTAssertEqual(Set(json.keys), ["nameCiphertext", "aboutCiphertext"], "no flagsCiphertext KEY (not null)")
        let count = world.server.requests(Self.putProfile).count
        let sent = try await manager.publishFlagsIfNeeded()
        XCTAssertFalse(sent)
        XCTAssertEqual(world.server.requests(Self.putProfile).count, count, "a linked device sends nothing")
    }
}
