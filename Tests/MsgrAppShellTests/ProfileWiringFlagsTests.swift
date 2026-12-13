import Foundation
import MsgrAPI
@testable import MsgrAppShell
import MsgrCore
import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-33.7-IOS AC2, the SIGNAL (not just the handler): the real Block screenshots save path
/// (`PrivacyPreferencesCache.save`) reaches `ProfileManager` through the shell's `ProfileHub`, so a primary device's
/// PUT carries a flag that opens to `!blockScreenshots`, an unchanged save sends nothing, and a linked device sends
/// nothing at all. Each wait is on the stub server's own arrival signal (a held request), bounded; no fixed sleep
/// stands in for an effect.
final class ProfileWiringFlagsTests: XCTestCase {
    private static let route = "PUT /v1/profile"
    private var fixture: ShellFixture?

    override func tearDown() async throws {
        fixture?.remove()
        fixture = nil
    }

    private struct Rig {
        let fixture: ShellFixture
        let cache: PrivacyPreferencesCache
        let hub: ProfileHub
    }

    private func rig() throws -> Rig {
        let fixture = try ShellFixture()
        self.fixture = fixture
        fixture.server.on(Self.route, RouteResponse(status: 204, body: Data()))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RouteStubURLProtocol.self]
        let cache = PrivacyPreferencesCache(database: fixture.launch)
        let hub = ProfileHub(
            database: fixture.launch,
            baseURL: fixture.server.client.baseURL,
            session: URLSession(configuration: config),
            preferences: cache
        )
        return Rig(fixture: fixture, cache: cache, hub: hub)
    }

    private func flag(_ request: URLRequest?, key: Data) throws -> Bool? {
        let body = try XCTUnwrap(request?.httpBody)
        let decoded = try MsgrWire.makeDecoder().decode(ProfileWriteRequest.self, from: body)
        return decoded.flagsCiphertext.flatMap { ProfileCipher.openFlags($0, profileKey: key) }
    }

    /// Saves the Privacy preferences with `blockScreenshots` and waits (bounded) for the PUT the change must cause.
    private func change(_ blocked: Bool, in rig: Rig) async throws {
        let arrived = expectation(description: "the profile PUT after blockScreenshots = \(blocked)")
        rig.fixture.server.hold(Self.route) { arrived.fulfill() }
        var preferences = try rig.cache.load()
        preferences.blockScreenshots = blocked
        try rig.cache.save(preferences)
        await fulfillment(of: [arrived], timeout: 10)
        rig.fixture.server.release(Self.route)
    }

    /// The setting switched OFF publishes true, switched ON publishes false, an unchanged save publishes nothing.
    func testSavingBlockScreenshotsPublishesAFlagThatOpensToTheNewSetting() async throws {
        let rig = try rig()
        let parts = try rig.hub.parts(for: rig.fixture.credential)
        let key = try XCTUnwrap(parts.profiles.localProfileKey())
        // Launch: Block screenshots defaults ON, so the launch publish says "not allowed".
        let launched = try await parts.manager.uploadIfNeeded()
        XCTAssertTrue(launched)
        XCTAssertEqual(try flag(rig.fixture.server.requests(Self.route).last, key: key), false)

        try await change(false, in: rig)
        XCTAssertEqual(rig.fixture.server.requests(Self.route).count, 2)
        XCTAssertEqual(try flag(rig.fixture.server.requests(Self.route).last, key: key), true)

        // An unchanged save: no signal, so the next PUT is the changed one (count 3) and not an extra one.
        var same = try rig.cache.load()
        same.blockScreenshots = false
        try rig.cache.save(same)
        try await change(true, in: rig)
        XCTAssertEqual(rig.fixture.server.requests(Self.route).count, 3, "an unchanged save sent a PUT")
        XCTAssertEqual(try flag(rig.fixture.server.requests(Self.route).last, key: key), false)
    }

    /// A linked device (deviceId 2) never publishes, whatever the setting does: the observer is wired, the manager
    /// answers false and sends nothing.
    func testALinkedDeviceNeverPublishesWhenTheSettingChanges() async throws {
        let rig = try rig()
        let linked = DeviceCredential(aci: rig.fixture.credential.aci, deviceId: 2, password: "pw")
        _ = try rig.hub.parts(for: linked)

        var preferences = try rig.cache.load()
        preferences.blockScreenshots = false
        try rig.cache.save(preferences)

        let sent = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            !rig.fixture.server.requests(Self.route).isEmpty
        }, object: nil)
        sent.isInverted = true
        await fulfillment(of: [sent], timeout: 1)
        XCTAssertTrue(rig.fixture.server.requests.isEmpty, "a linked device sent a request")
    }

    /// A hub built over one cache ignores another cache's changes: the signal carries its source, so a second account's
    /// or test's cache never publishes through this one.
    func testAnotherCachesChangeDoesNotPublish() async throws {
        let rig = try rig()
        _ = try rig.hub.parts(for: rig.fixture.credential)
        let stranger = PrivacyPreferencesCache(database: rig.fixture.launch)

        var preferences = try stranger.load()
        preferences.blockScreenshots = false
        try stranger.save(preferences)

        let sent = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            !rig.fixture.server.requests(Self.route).isEmpty
        }, object: nil)
        sent.isInverted = true
        await fulfillment(of: [sent], timeout: 1)
        XCTAssertTrue(rig.fixture.server.requests.isEmpty)
    }

    /// The Profile screen's own dot follows the real save path while the screen is up: the live editor relays the
    /// current answer, then the new one after `PrivacyPreferencesCache.save` changed Block screenshots — no reopen.
    func testTheLiveEditorRelaysASettingChangeToAnOpenProfileScreen() async throws {
        let rig = try rig()
        let editor = LiveProfileEditor(hub: rig.hub, credential: rig.fixture.credential)
        let initial = expectation(description: "the current answer (Block screenshots on: no dot)")
        let changed = expectation(description: "the answer after Block screenshots was turned off")
        let relayed = RelayedFlags(expectations: [initial, changed])
        let observing = Task { await editor.observeAllowsScreenshots { relayed.record($0) } }
        await fulfillment(of: [initial], timeout: 5)

        var preferences = try rig.cache.load()
        preferences.blockScreenshots = false
        try rig.cache.save(preferences)
        await fulfillment(of: [changed], timeout: 5)

        XCTAssertEqual(relayed.values, [false, true])
        observing.cancel()
        await observing.value
    }

    /// An unreadable store is "unreadable", never a published false: the reader answers nil, so a primary whose setting
    /// cannot be read sends no flag at launch.
    func testAnUnreadableSettingIsNeverPublished() async throws {
        let fixture = try ShellFixture()
        self.fixture = fixture
        fixture.server.on(Self.route, RouteResponse(status: 204, body: Data()))
        let unreadable = LaunchDatabase { () throws(MsgrStorageError) -> MsgrDatabase in throw .readFailed }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RouteStubURLProtocol.self]
        let readable = ProfileHub(
            database: fixture.launch,
            baseURL: fixture.server.client.baseURL,
            session: URLSession(configuration: config),
            preferences: PrivacyPreferencesCache(database: unreadable)
        )
        let parts = try readable.parts(for: fixture.credential)

        let uploaded = try await parts.manager.uploadIfNeeded()

        XCTAssertFalse(uploaded)
        XCTAssertTrue(fixture.server.requests.isEmpty, "an unreadable setting reached the relay")
    }
}

/// Records each relayed flag and fulfils one expectation per relay, in order.
private final class RelayedFlags: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [XCTestExpectation]
    private var recorded: [Bool] = []

    init(expectations: [XCTestExpectation]) {
        pending = expectations
    }

    var values: [Bool] {
        lock.withLock { recorded }
    }

    func record(_ value: Bool) {
        let expectation: XCTestExpectation? = lock.withLock {
            recorded.append(value)
            return pending.isEmpty ? nil : pending.removeFirst()
        }
        expectation?.fulfill()
    }
}
