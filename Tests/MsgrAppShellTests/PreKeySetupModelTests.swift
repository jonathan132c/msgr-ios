import Foundation
import LibSignalClient
import MsgrAPI
@testable import MsgrAppShell
import MsgrProtocol
import MsgrSecurity
import MsgrStorage
import XCTest

final class PreKeySetupModelTests: XCTestCase {
    @MainActor
    func testMainActorRemainsResponsiveWhileFactoryIsBlocked() async {
        let entered = expectation(description: "factory entered background worker")
        let release = DispatchSemaphore(value: 0)
        let model = PreKeySetupModel {
            XCTAssertFalse(Thread.isMainThread)
            entered.fulfill()
            XCTAssertEqual(release.wait(timeout: .now() + 5), .success, "main actor must release the factory")
            throw MsgrStorageError.keychainUnavailable
        }
        model.start()
        await fulfillment(of: [entered], timeout: 2)
        XCTAssertEqual(model.state, .idle)
        release.signal()
        await finish(model)
    }

    @MainActor
    func testFactoryFailureRunsOffMainAndRetriesWithoutFinishing() async {
        let first = expectation(description: "first off-main factory attempt")
        let second = expectation(description: "retry off-main factory attempt")
        let attempts = FactoryAttempts(first: first, second: second)
        let model = PreKeySetupModel {
            attempts.record()
            throw MsgrStorageError.keychainUnavailable
        }
        model.start()
        model.rotateIfNeeded()
        await fulfillment(of: [first], timeout: 2)
        await finish(model)
        XCTAssertEqual(model.state, .idle)
        XCTAssertEqual(attempts.count, 1)
        model.start()
        await fulfillment(of: [second], timeout: 2)
        await finish(model)
        XCTAssertEqual(model.state, .idle)
        XCTAssertEqual(attempts.count, 2)
    }

    @MainActor
    func testFailedConstructionRecoversAndCachesCompletedManager() async throws {
        let fixture = try SetupFixture()
        defer { fixture.remove() }
        try fixture.store.markUploaded(signedPreKeyId: 1, lastResortKyberId: 2, initial: true, at: 1)
        let first = expectation(description: "failed construction")
        let second = expectation(description: "successful construction")
        let attempts = FactoryAttempts(first: first, second: second)
        let manager = fixture.manager()
        let model = PreKeySetupModel {
            attempts.record()
            if attempts.count == 1 {
                throw MsgrStorageError.keychainUnavailable
            }
            return manager
        }
        model.start()
        await finish(model)
        XCTAssertEqual(model.state, .idle)
        model.start()
        await finish(model)
        XCTAssertEqual(model.state, .ready)
        model.start()
        await finish(model)
        XCTAssertEqual(attempts.count, 2)
        XCTAssertTrue(fixture.server.requests.isEmpty)
        await fulfillment(of: [first, second], timeout: 2)
    }

    @MainActor
    func testPendingUploadFinishesAndDuplicateTriggersDoNotOverlap() async throws {
        let fixture = try SetupFixture()
        defer { fixture.remove() }
        let arrived = expectation(description: "initial upload parked")
        fixture.server.hold("PUT /v1/keys") { arrived.fulfill() }
        let manager = fixture.manager()
        let model = PreKeySetupModel { manager }
        model.start()
        await fulfillment(of: [arrived], timeout: 5)
        XCTAssertEqual(model.state, .finishing)
        model.start()
        model.rotateIfNeeded()
        fixture.server.release("PUT /v1/keys")
        await finish(model)
        XCTAssertEqual(model.state, .ready)
        XCTAssertEqual(fixture.server.requests.count, 1)
    }

    @MainActor
    func testUnavailableIdentityRemainsNonterminalAndRecovers() async throws {
        let fixture = try SetupFixture()
        defer { fixture.remove() }
        let keychain = ToggleKeychain(base: fixture.keychain)
        let manager = PreKeyManager(
            store: MsgrSignalProtocolStore(database: fixture.database, keychain: keychain),
            client: fixture.server.client
        )
        let model = PreKeySetupModel { manager }
        model.start()
        await finish(model)
        XCTAssertEqual(model.state, .idle)
        XCTAssertTrue(fixture.server.requests.isEmpty)
        keychain.recover()
        model.rotateIfNeeded()
        await finish(model)
        XCTAssertEqual(model.state, .ready)
        XCTAssertEqual(fixture.server.requests.count, 1)
    }

    @MainActor
    func testMissingIdentityIsTerminal() async throws {
        let fixture = try SetupFixture()
        defer { fixture.remove() }
        try fixture.keychain.delete(.identityKeyPair)
        let manager = fixture.manager()
        let model = PreKeySetupModel { manager }
        model.start()
        await finish(model)
        XCTAssertEqual(model.state, .reregisterRequired)
        try fixture.keychain.set(IdentityKeyPair.generate().serialize(), for: .identityKeyPair)
        model.rotateIfNeeded()
        await finish(model)
        XCTAssertEqual(model.state, .reregisterRequired)
        XCTAssertTrue(fixture.server.requests.isEmpty)
    }

    @MainActor
    func testServerIdentityMismatchIsTerminal() async throws {
        let fixture = try SetupFixture(status: 409)
        defer { fixture.remove() }
        let manager = fixture.manager()
        let model = PreKeySetupModel { manager }
        model.start()
        await finish(model)
        XCTAssertEqual(model.state, .reregisterRequired)
        model.start()
        await finish(model)
        XCTAssertEqual(fixture.server.requests.count, 1)
    }

    @MainActor
    private func finish(_ model: PreKeySetupModel) async {
        let completed = expectation(description: "setup lifecycle run completed")
        Task {
            await model.waitForCurrentRun()
            completed.fulfill()
        }
        await fulfillment(of: [completed], timeout: 5)
    }
}

private struct SetupFixture {
    let directory: URL
    let keychain: InMemoryKeychain
    let database: MsgrDatabase
    let store: MsgrSignalProtocolStore
    let server: RouteStubURLProtocol.Server

    init(status: Int = 204) throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        keychain = InMemoryKeychain(seed: [
            KeychainItem.identityKeyPair.rawValue: IdentityKeyPair.generate().serialize(),
        ])
        database = try MsgrDatabase.open(
            at: directory.appendingPathComponent(MsgrDatabase.fileName), keychain: keychain
        )
        store = MsgrSignalProtocolStore(database: database, keychain: keychain)
        server = RouteStubURLProtocol.makeServer(
            credential: DeviceCredential(aci: UUID().uuidString, deviceId: 1, password: "test")
        )
        server.on(
            "PUT /v1/keys",
            .json(status, #"{"error":{"code":"IDENTITY_KEY_MISMATCH","message":"m","requestId":"r"}}"#)
        )
    }

    func manager() -> PreKeyManager {
        PreKeyManager(store: store, client: server.client)
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }
}

private final class ToggleKeychain: KeychainStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var unavailable = true
    private let base: InMemoryKeychain

    init(base: InMemoryKeychain) {
        self.base = base
    }

    func recover() {
        lock.withLock { unavailable = false }
    }

    func get(account: String) throws(KeychainError) -> Data? {
        if lock.withLock({ unavailable }) {
            throw .unexpectedStatus(-25308)
        }
        return try base.get(account: account)
    }

    func set(_ data: Data, account: String) throws(KeychainError) {
        try base.set(data, account: account)
    }

    func delete(account: String) throws(KeychainError) {
        try base.delete(account: account)
    }
}

private final class FactoryAttempts: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    private let first: XCTestExpectation
    private let second: XCTestExpectation

    init(first: XCTestExpectation, second: XCTestExpectation) {
        self.first = first
        self.second = second
    }

    var count: Int {
        lock.withLock { value }
    }

    func record() {
        XCTAssertFalse(Thread.isMainThread)
        let attempt = lock.withLock {
            value += 1
            return value
        }
        if attempt == 1 {
            first.fulfill()
        }
        if attempt == 2 {
            second.fulfill()
        }
    }
}
