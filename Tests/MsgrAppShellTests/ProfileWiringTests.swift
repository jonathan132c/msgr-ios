import Foundation
import MsgrAPI
@testable import MsgrAppShell
import MsgrCore
import MsgrProtocol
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

    /// The live environment over `fixture`'s database and `hub`.
    private static func environment(_ fixture: ShellFixture, hub: ProfileHub) -> AppEnvironment {
        AppEnvironment(
            baseURL: fixture.server.client.baseURL,
            keychain: fixture.keychain,
            database: fixture.launch,
            preferences: PrivacyPreferencesCache(database: fixture.launch),
            profiles: hub,
            attachmentStore: EncryptedAttachmentStore(root: fixture.directory.appendingPathComponent("attachments")),
            attachmentTransport: URLSessionAttachmentTransport()
        )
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
        let environment = Self.environment(fixture, hub: hub)
        let model = environment.makePrivacySettings(
            credential: fixture.credential, appLock: environment.makeAppLock(), mode: .phone
        )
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

    @MainActor
    func testUnicodeProfileErrorsIdentifyTheFieldAndKeepTheStoredProfile() async throws {
        let fixture = try ShellFixture()
        self.fixture = fixture
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RouteStubURLProtocol.self]
        let hub = ProfileHub(
            database: fixture.launch,
            baseURL: fixture.server.client.baseURL,
            session: URLSession(configuration: config)
        )
        fixture.server.on("PUT /v1/profile", RouteResponse(status: 204, body: Data()))
        let editor = LiveProfileEditor(hub: hub, credential: fixture.credential)
        _ = try await editor.save(EditableProfile(name: "Mara", about: "Original", avatar: nil))
        let model = ProfileModel(editor: editor)
        await model.load()
        model.name = String(repeating: "界", count: 43)
        let invalidName = await model.save()
        XCTAssertFalse(invalidName)
        XCTAssertEqual(model.message, "That name is too long or contains an unsupported character.")
        XCTAssertEqual(model.name, String(repeating: "界", count: 43), "keep the draft for correction")
        XCTAssertEqual(fixture.server.requests("PUT /v1/profile").count, 1)
        XCTAssertEqual(try ProfileStore(database: fixture.database).localProfile()?.name, "Mara")
        model.name = "Mara"
        model.about = String(repeating: "😀", count: 129)
        let invalidAbout = await model.save()
        XCTAssertFalse(invalidAbout)
        XCTAssertEqual(model.message, "That about text is too long or contains an unsupported character.")
        XCTAssertEqual(try ProfileStore(database: fixture.database).localProfile()?.about, "Original")
        XCTAssertEqual(fixture.server.requests("PUT /v1/profile").count, 1)
        model.name = String(repeating: "😀", count: 32)
        model.about = String(repeating: "😀", count: 128)
        let boundary = await model.save()
        XCTAssertTrue(boundary, "valid 128/512-byte text must still upload")
        XCTAssertEqual(fixture.server.requests("PUT /v1/profile").count, 2)
    }

    func testLiveEditorRefusesOverlengthTextBeforeValueTypesCanTruncateIt() async throws {
        let fixture = try ShellFixture()
        self.fixture = fixture
        let hub = ProfileHub(database: fixture.launch, baseURL: fixture.server.client.baseURL)
        let editor = LiveProfileEditor(hub: hub, credential: fixture.credential)
        for edit in [
            EditableProfile(name: String(repeating: "a", count: 65), about: "", avatar: nil),
            EditableProfile(name: "Mara", about: String(repeating: "a", count: 141), avatar: nil),
            EditableProfile(name: "Mara\0", about: "", avatar: nil),
        ] {
            do {
                _ = try await editor.save(edit)
                XCTFail("invalid text was silently truncated or saved")
            } catch {
                XCTAssertTrue(error == .invalidName || error == .invalidAbout)
            }
        }
        XCTAssertNil(try ProfileStore(database: fixture.database).localProfileKey(), "validation created a key")
        XCTAssertTrue(fixture.server.requests.isEmpty)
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
