import Foundation
@testable import MsgrAPI
@testable import MsgrProtocol
import MsgrSecurity
import XCTest

final class BackupEnrollmentConcurrencyTests: XCTestCase {
    private final class HeldMarkerRead: KeychainStoring, @unchecked Sendable {
        let backing = InMemoryKeychain()
        let release = DispatchSemaphore(value: 0)
        private let lock = NSLock()
        private var hold = true
        let arrived: @Sendable () -> Void

        init(arrived: @escaping @Sendable () -> Void) {
            self.arrived = arrived
        }

        func set(_ data: Data, account: String) throws(KeychainError) {
            try backing.set(data, account: account)
        }

        func get(account: String) throws(KeychainError) -> Data? {
            let pauses = lock.withLock {
                guard hold, account == KeychainItem.backupEnrollmentPending.rawValue else { return false }
                hold = false
                return true
            }
            if pauses {
                arrived(); release.wait()
            }
            return try backing.get(account: account)
        }

        func delete(account: String) throws(KeychainError) {
            try backing.delete(account: account)
        }
    }

    private final class FinalMarkerDeletionFailure: KeychainStoring, @unchecked Sendable {
        let backing = InMemoryKeychain()
        private let lock = NSLock()
        private var shouldFail = true

        func set(_ data: Data, account: String) throws(KeychainError) {
            try backing.set(data, account: account)
        }

        func get(account: String) throws(KeychainError) -> Data? {
            try backing.get(account: account)
        }

        func delete(account: String) throws(KeychainError) {
            let fail = lock.withLock {
                guard shouldFail, account == KeychainItem.backupEnrollmentPending.rawValue else { return false }
                shouldFail = false
                return true
            }
            if fail {
                throw .unexpectedStatus(-25308)
            }
            try backing.delete(account: account)
        }
    }

    func testFinalMarkerDeletionFailurePreservesRetryAuthorityAfterPreferencesCommit() async throws {
        let server = RouteStubURLProtocol.makeServer()
        server.on("PUT /v1/backups/auth", RouteResponse(status: 204, body: Data()))
        let keychain = FinalMarkerDeletionFailure()
        let key = try BackupKeysVectorTests.vectorKey()
        let enroller = BackupEnroller(client: server.client, keychain: keychain)
        do {
            try await enroller.enroll(key)
            XCTFail("final marker removal must fail")
        } catch { XCTAssertEqual(error, .keychainUnavailable) }
        XCTAssertEqual(
            try keychain.get(.backupEnrollmentPending),
            Data([1]),
            "committed preferences need the unfinished-setup marker to authorize retry"
        )
        XCTAssertNil(try BackupEnroller.storedKeys(in: keychain))
        let unavailable = RouteStubURLProtocol.makeServer()
        unavailable.on("PUT /v1/backups/auth", RouteResponse(status: 503, body: Data()))
        do {
            try await BackupEnroller(client: unavailable.client, keychain: keychain).enroll(key)
            XCTFail("the recovery retry must fail at the server")
        } catch { XCTAssertEqual(error, .network) }
        XCTAssertEqual(
            try keychain.get(.backupEnrollmentPending),
            Data([1]),
            "a failed retry must retain authority for the next retry"
        )
        server.on("PUT /v1/backups/auth", RouteResponse(status: 204, body: Data()))
        try await enroller.enroll(key)
        XCTAssertNotNil(try BackupEnroller.storedKeys(in: keychain))
        XCTAssertNil(try keychain.get(.backupEnrollmentPending))
    }

    func testAStoredKeyReadAndEnrollmentCannotInterleaveTheirSnapshots() async throws {
        let arrived = expectation(description: "stored-key read owns its snapshot")
        let keychain = HeldMarkerRead { arrived.fulfill() }
        defer { keychain.release.signal() }
        let reader = Task.detached { try BackupEnroller.storedKeys(in: keychain) }
        await fulfillment(of: [arrived], timeout: 5)
        let server = RouteStubURLProtocol.makeServer()
        server.on("PUT /v1/backups/auth", RouteResponse(status: 204, body: Data()))
        do {
            try await BackupEnroller(client: server.client, keychain: keychain)
                .enroll(BackupKeysVectorTests.vectorKey())
            XCTFail("enrollment must not mutate keys while a reader owns the prior marker snapshot")
        } catch let failure as BackupEnrollmentFailure { XCTAssertEqual(failure, .refused) }
        XCTAssertTrue(server.requests.isEmpty)
        keychain.release.signal()
        let value = try await reader.value
        XCTAssertNil(value)
    }
}
