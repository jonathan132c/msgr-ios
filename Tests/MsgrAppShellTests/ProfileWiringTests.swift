import Foundation
import MsgrAPI
@testable import MsgrAppShell
import MsgrCore
import MsgrSettingsFeature
@testable import MsgrStorage
import XCTest

/// MSGR-2.9-IOS: the shell's profile hub creates the account's one key on first use and never another, the
/// discoverability sync marks a choice synced only after a 2xx, and the Profile screen's editor reports a failed
/// upload as saved locally.
final class ProfileWiringTests: XCTestCase {
    private var fixture: ShellFixture?

    override func tearDown() async throws {
        fixture?.remove()
        fixture = nil
    }

    func testTheHubCreatesOneKeyAndReusesItsParts() throws {
        let fixture = try ShellFixture()
        self.fixture = fixture
        let hub = ProfileHub(database: fixture.launch, baseURL: fixture.server.client.baseURL)
        XCTAssertNil(try ProfileStore(database: fixture.database).localProfileKey())

        let key = try XCTUnwrap(hub.localProfileKey(for: fixture.credential))
        _ = try hub.parts(for: fixture.credential)
        XCTAssertEqual(hub.localProfileKey(for: fixture.credential), key)
        XCTAssertEqual(
            try fixture.database.queue.read { db in try Int.fetchOne(db, sql: "SELECT count(*) FROM local_profile") },
            1
        )
    }

    func testDiscoverabilityIsSyncedOnlyAfterA2xxAndThenNotResent() async throws {
        let fixture = try ShellFixture()
        self.fixture = fixture
        let route = "PUT /v1/accounts/discoverability"
        fixture.server.on(route, RouteResponse(status: 503), RouteResponse(status: 204, body: Data()))
        let preferences = PreferencesStore(database: fixture.database)
        var prefs = try preferences.read()
        prefs.findByNumber = .nobody
        try preferences.write(prefs)
        let sync = DiscoverabilitySync(preferences: preferences, client: fixture.server.client)

        let first = await sync.syncIfNeeded()
        XCTAssertFalse(first)
        XCTAssertEqual(try preferences.pendingDiscoverability(), .nobody)
        let second = await sync.syncIfNeeded()
        XCTAssertTrue(second)
        XCTAssertNil(try preferences.pendingDiscoverability())
        let third = await sync.syncIfNeeded()
        XCTAssertTrue(third)

        let bodies = fixture.server.requests(route)
            .compactMap { $0.httpBody.flatMap { String(data: $0, encoding: .utf8) } }
        XCTAssertEqual(bodies, [#"{"byNumber":false}"#, #"{"byNumber":false}"#])
    }

    func testForegroundRetriesNeverOverlapDiscoverabilityWrites() async throws {
        let fixture = try ShellFixture()
        self.fixture = fixture
        let preferences = PreferencesStore(database: fixture.database)
        var prefs = try preferences.read()
        prefs.findByNumber = .nobody
        try preferences.write(prefs)
        prefs.findByNumber = .everyone
        try preferences.write(prefs)
        let sync = DiscoverabilitySync(preferences: preferences, client: fixture.server.client)
        let route = "PUT /v1/accounts/discoverability"
        fixture.server.on(route, RouteResponse(status: 204, body: Data()), RouteResponse(status: 204, body: Data()))
        let firstArrived = expectation(description: "first PUT parked")
        fixture.server.hold(route) { firstArrived.fulfill() }
        let first = Task { await sync.syncIfNeeded() }
        await fulfillment(of: [firstArrived], timeout: 2)

        prefs.findByNumber = .nobody
        try preferences.write(prefs)
        let overlapping = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in fixture.server.requests(route).count > 1 }, object: nil
        )
        overlapping.isInverted = true
        let second = Task { await sync.syncIfNeeded() }
        await fulfillment(of: [overlapping], timeout: 1.2)
        fixture.server.release(route)
        let firstResult = await first.value
        let secondResult = await second.value
        XCTAssertTrue(firstResult)
        XCTAssertTrue(secondResult)
        XCTAssertNil(try preferences.pendingDiscoverability())
    }

    @MainActor
    func testLivePrivacyAndForegroundShareTheWriterAndFirstEveryoneIsExplicit() async throws {
        let fixture = try ShellFixture()
        self.fixture = fixture
        let route = "PUT /v1/accounts/discoverability"
        fixture.server.on(route, RouteResponse(status: 204, body: Data()), RouteResponse(status: 204, body: Data()))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RouteStubURLProtocol.self]
        let hub = ProfileHub(
            database: fixture.launch,
            baseURL: fixture.server.client.baseURL,
            session: URLSession(configuration: config)
        )
        let cache = PrivacyPreferencesCache(database: fixture.launch)
        let environment = AppEnvironment(
            baseURL: fixture.server.client.baseURL,
            keychain: fixture.keychain,
            database: fixture.launch,
            preferences: cache,
            profiles: hub
        )
        let model = environment.makePrivacySettings(credential: fixture.credential, appLock: environment.makeAppLock())
        XCTAssertEqual(model.sections.flatMap(\.rows).first { $0.kind == .findByNumber }?.valueText, "Choose…")
        let sync = try hub.parts(for: fixture.credential).discoverability
        let firstArrived = expectation(description: "explicit Everyone parked")
        fixture.server.hold(route) { firstArrived.fulfill() }
        let everyone = Task { await model.setFindByNumber(.everyone) }
        await fulfillment(of: [firstArrived], timeout: 2)
        let nobody = Task { await model.setFindByNumber(.nobody) }
        let foreground = Task { await sync.syncIfNeeded() }
        let persisted = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            (try? PreferencesStore(database: fixture.database).read().findByNumber) == .nobody
        }, object: nil)
        await fulfillment(of: [persisted], timeout: 2)
        let overlapping = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            fixture.server.requests(route).count > 1
        }, object: nil)
        overlapping.isInverted = true
        await fulfillment(of: [overlapping], timeout: 1.2)
        fixture.server.release(route)
        let results = await [everyone.value, nobody.value, foreground.value]
        XCTAssertEqual(results, [true, true, true])
        XCTAssertEqual(
            fixture.server.requests(route).compactMap(\.httpBody),
            [Data(#"{"byNumber":true}"#.utf8), Data(#"{"byNumber":false}"#.utf8)]
        )
        XCTAssertNil(try PreferencesStore(database: fixture.database).pendingDiscoverability())
        XCTAssertEqual(model.preferences.findByNumber, .nobody)
        _ = await sync.syncIfNeeded()
        XCTAssertEqual(fixture.server.requests(route).count, 2)
    }

    func testUnknownLocalDefaultDoesNotOverwriteAnExistingRemoteNobody() async throws {
        let fixture = try ShellFixture()
        self.fixture = fixture
        let route = "PUT /v1/accounts/discoverability"
        fixture.server.on(route, RouteResponse(status: 204, body: Data()))
        let preferences = PreferencesStore(database: fixture.database)
        let sync = DiscoverabilitySync(preferences: preferences, client: fixture.server.client)
        let synced = await sync.syncIfNeeded()
        XCTAssertTrue(synced)
        XCTAssertEqual(fixture.server.requests(route).count, 0, "unknown local state must preserve remote Nobody")
    }

    func testTheEditorReportsAFailedUploadAsSavedLocallyAndTheForegroundRetryUploadsIt() async throws {
        let fixture = try ShellFixture()
        self.fixture = fixture
        fixture.server.on("PUT /v1/profile", RouteResponse(status: 503), RouteResponse(status: 204, body: Data()))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RouteStubURLProtocol.self]
        let hub = ProfileHub(
            database: fixture.launch,
            baseURL: fixture.server.client.baseURL,
            session: URLSession(configuration: configuration)
        )
        let editor = LiveProfileEditor(hub: hub, credential: fixture.credential)

        let saved = try await editor.save(EditableProfile(name: "Mara", about: "", avatar: nil))
        XCTAssertEqual(saved, .savedLocally)
        let loaded = try await editor.load()
        XCTAssertEqual(loaded.name, "Mara", "the edit is kept on this phone")
        let parts = try hub.parts(for: fixture.credential)
        XCTAssertTrue(try XCTUnwrap(try parts.profiles.localProfile()).needsUpload)

        await DeliveryModel.runProfileLifecycle(parts)

        XCTAssertFalse(try XCTUnwrap(try parts.profiles.localProfile()).needsUpload, "the foreground retry uploaded")
        XCTAssertEqual(fixture.server.requests("PUT /v1/profile").count, 2)
    }
}
