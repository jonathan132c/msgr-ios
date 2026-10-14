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
