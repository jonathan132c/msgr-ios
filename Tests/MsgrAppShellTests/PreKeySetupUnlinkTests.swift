import Foundation
import LibSignalClient
import MsgrAPI
@testable import MsgrAppShell
import MsgrProtocol
import MsgrSecurity
import MsgrStorage
import XCTest

/// MSGR-32.8-IOS: a 401 on the prekey upload of a LINKED device is the unlink path's to judge — the client's signal
/// reaches `DeviceUnlink` — and never the phone's Re-register screen; a phone keeps `.reregisterRequired`.
final class PreKeySetupUnlinkTests: XCTestCase {
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0

        func increment() {
            lock.withLock { value += 1 }
        }

        var count: Int {
            lock.withLock { value }
        }
    }

    private struct Fixture {
        let directory: URL
        let server: RouteStubURLProtocol.Server
        let manager: PreKeyManager

        init(deviceId: Int, rejected: Counter) throws {
            directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let keychain = InMemoryKeychain(seed: [
                KeychainItem.identityKeyPair.rawValue: IdentityKeyPair.generate().serialize(),
            ])
            let database = try MsgrDatabase.open(
                at: directory.appendingPathComponent(MsgrDatabase.fileName), keychain: keychain
            )
            server = RouteStubURLProtocol.makeServer(
                credential: DeviceCredential(aci: UUID().uuidString, deviceId: deviceId, password: "test"),
                credentialRejection: CredentialRejectionSignal { rejected.increment() }
            )
            server.on("PUT /v1/keys", .json(401, #"{"error":{"code":"UNAUTHORIZED","message":"m","requestId":"r"}}"#))
            manager = PreKeyManager(
                store: MsgrSignalProtocolStore(database: database, keychain: keychain), client: server.client
            )
        }

        func remove() {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    @MainActor
    private func run(_ model: PreKeySetupModel) async {
        model.start()
        let completed = expectation(description: "setup lifecycle run completed")
        Task {
            await model.waitForCurrentRun()
            completed.fulfill()
        }
        await fulfillment(of: [completed], timeout: 5)
    }

    @MainActor
    func testALinkedDevice401NeverShowsTheRegisterAgainScreenAndTellsTheUnlinkPath() async throws {
        let rejected = Counter()
        let fixture = try Fixture(deviceId: 2, rejected: rejected)
        defer { fixture.remove() }
        let manager = fixture.manager
        let model = PreKeySetupModel(reregistersOnRejection: false) { manager }

        await run(model)

        XCTAssertNotEqual(model.state, .reregisterRequired)
        XCTAssertEqual(rejected.count, 1, "the rejected upload reached the signal")
        XCTAssertEqual(fixture.server.requests("PUT /v1/keys").count, 1)
    }

    @MainActor
    func testAPhone401KeepsTheRegisterAgainScreen() async throws {
        let rejected = Counter()
        let fixture = try Fixture(deviceId: 1, rejected: rejected)
        defer { fixture.remove() }
        let manager = fixture.manager
        let model = PreKeySetupModel { manager }

        await run(model)

        XCTAssertEqual(model.state, .reregisterRequired)
    }
}
