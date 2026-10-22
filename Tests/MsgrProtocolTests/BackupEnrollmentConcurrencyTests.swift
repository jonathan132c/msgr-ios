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
