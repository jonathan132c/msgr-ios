import Foundation
import LibSignalClient
@testable import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
import MsgrSecurity
import XCTest

/// MSGR-9.3-IOS AC3: `PUT /backups/auth` registers the vector's derived libsignal public key; the derived keys reach
/// the Keychain only after a 2xx; a refused or unreachable registration and a failed Keychain write leave nothing; and
/// neither the 40 recovery-key bytes nor their written form is ever stored.
final class BackupEnrollerTests: XCTestCase {
    private static let route = "PUT /v1/backups/auth"

    private final class TransientRollbackKeychain: KeychainStoring, @unchecked Sendable {
        let backing = InMemoryKeychain()
        private let lock = NSLock()
        private var failing = true

        func recover() {
            lock.withLock { failing = false }
        }

        func set(_ data: Data, account: String) throws(KeychainError) {
            if lock.withLock({ failing && account == KeychainItem.backupArchiveKey.rawValue }) {
                throw .unexpectedStatus(-25308)
            }
            try backing.set(data, account: account)
        }

        func get(account: String) throws(KeychainError) -> Data? {
            try backing.get(account: account)
        }

        func delete(account: String) throws(KeychainError) {
            if lock.withLock({ failing && account == KeychainItem.backupAuthKey.rawValue }) {
                throw .unexpectedStatus(-25308)
            }
            try backing.delete(account: account)
        }
    }

    func testFailedRollbackCanRecoverWithoutDeletingACommittedBackup() async throws {
        let server = RouteStubURLProtocol.makeServer()
        server.on(Self.route, RouteResponse(status: 204, body: Data()))
        let keychain = TransientRollbackKeychain()
        let key = try BackupKeysVectorTests.vectorKey()
        let enroller = BackupEnroller(client: server.client, keychain: keychain)
        do {
            try await enroller.enroll(key)
            XCTFail("the first key write must fail")
        } catch { XCTAssertEqual(error, .keychainUnavailable) }
        XCTAssertNotNil(try keychain.get(.backupAuthKey), "the rollback failure actually left an item")
        keychain.recover()
        try await enroller.enroll(key)
        XCTAssertNotNil(try BackupEnroller.storedKeys(in: keychain))
        XCTAssertEqual(server.requests.count, 2)
    }

    func testFailedReplacementNeverDeletesPreviouslyCommittedBackupKeys() async throws {
        let server = RouteStubURLProtocol.makeServer()
        server.on(Self.route, RouteResponse(status: 204, body: Data()))
        let keychain = InMemoryKeychain()
        let key = try BackupKeysVectorTests.vectorKey()
        let old = try BackupKeys(recoveryKey: key)
        try keychain.set(old.backupId, for: .backupId)
        try keychain.set(old.authKeyBytes, for: .backupAuthKey)
        try keychain.set(old.archiveKey, for: .backupArchiveKey)
        enum PersistenceFailure: Error { case refused }
        do {
            try await BackupEnroller(client: server.client, keychain: keychain).enroll(key) {
                throw PersistenceFailure.refused
            }
            XCTFail("setup must refuse a replacement of already committed keys")
        } catch {
            XCTAssertEqual(error, .refused)
        }
        XCTAssertEqual(server.requests.count, 0)
        XCTAssertEqual(try keychain.get(.backupId), old.backupId)
        XCTAssertEqual(try keychain.get(.backupAuthKey), old.authKeyBytes)
        XCTAssertEqual(try keychain.get(.backupArchiveKey), old.archiveKey)
    }

    func testAnotherSetupCannotRegisterOrReplaceKeysWhileEnrollmentIsPending() async throws {
        let first = RouteStubURLProtocol.makeServer()
        let second = RouteStubURLProtocol.makeServer()
        first.on(Self.route, RouteResponse(status: 204, body: Data()))
        second.on(Self.route, RouteResponse(status: 204, body: Data()))
        let keychain = InMemoryKeychain()
        let key = try BackupKeysVectorTests.vectorKey()
        let arrived = expectation(description: "first registration pending")
        first.hold(Self.route) { arrived.fulfill() }
        let pending = Task { try await BackupEnroller(client: first.client, keychain: keychain).enroll(key) }
        await fulfillment(of: [arrived], timeout: 10)
        do {
            try await BackupEnroller(client: second.client, keychain: keychain).enroll(key)
            XCTFail("a second setup must be refused while another setup owns enrollment")
        } catch let failure as BackupEnrollmentFailure {
            XCTAssertEqual(failure, .refused)
        }
        XCTAssertEqual(second.requests.count, 0, "overlapping setup must not reach registration")
        XCTAssertTrue(keychain.accounts.isEmpty, "the pending enrollment has not received approval")
        first.release(Self.route)
        _ = try await pending.value
        XCTAssertEqual(try keychain.get(.backupId), try BackupKeys(recoveryKey: key).backupId)
        // Completion releases enrollment; another empty store can enroll, without replacing these keys.
        try await BackupEnroller(client: second.client, keychain: InMemoryKeychain()).enroll(key)
        XCTAssertEqual(second.requests.count, 1)
    }

    /// A Keychain whose writes to `failing` throw (the crypto side of a failure, distinct from the server's).
    private final class FailingKeychain: KeychainStoring, @unchecked Sendable {
        let backing = InMemoryKeychain()
        let failing: KeychainItem

        init(failing: KeychainItem) {
            self.failing = failing
        }

        func set(_ data: Data, account: String) throws(KeychainError) {
            guard account != failing.rawValue else { throw .unexpectedStatus(-25308) }
            try backing.set(data, account: account)
        }

        func get(account: String) throws(KeychainError) -> Data? {
            try backing.get(account: account)
        }

        func delete(account: String) throws(KeychainError) {
            try backing.delete(account: account)
        }
    }

    func testTheRegistrationCarriesTheVectorPublicKeyAndNoDeviceCredential() async throws {
        let server = RouteStubURLProtocol.makeServer(
            credential: DeviceCredential(aci: "00000000-0000-4000-8000-000000000001", deviceId: 1, password: "pw")
        )
        server.on(Self.route, RouteResponse(status: 204, body: Data()))
        let keychain = InMemoryKeychain()
        let key = try BackupKeysVectorTests.vectorKey()
        let vector = try BackupKeysVectorTests.vector()

        try await BackupEnroller(client: server.client, keychain: keychain).enroll(key)

        let request = try XCTUnwrap(server.requests(Self.route).first)
        XCTAssertEqual(server.requests.count, 1)
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"), "a backup is not tied to the account")
        let backupId = try XCTUnwrap(request.value(forHTTPHeaderField: BackupHeader.id).flatMap {
            Data(base64Encoded: $0)
        })
        XCTAssertEqual(BackupKeysVectorTests.hex(backupId), vector["backupId (hex)"])
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: String])
        XCTAssertEqual(Set(body.keys), ["publicKey"])
        let publicKey = try XCTUnwrap(body["publicKey"].flatMap { Data(base64Encoded: $0) })
        XCTAssertEqual(BackupKeysVectorTests.hex(publicKey), vector["auth public key (hex)"])
    }

    func testTheDerivedKeysAreStoredOnlyAfterA2xxAsTheExactDerivedBytes() async throws {
        let server = RouteStubURLProtocol.makeServer()
        let keychain = InMemoryKeychain()
        let key = try BackupKeysVectorTests.vectorKey()
        let derived = try BackupKeys(recoveryKey: key)
        let arrived = expectation(description: "PUT /backups/auth parked before its answer")
        server.on(Self.route, RouteResponse(status: 204, body: Data()))
        server.hold(Self.route) { arrived.fulfill() }

        let enroller = BackupEnroller(client: server.client, keychain: keychain)
        let enrollment = Task { try await enroller.enroll(key) }
        await fulfillment(of: [arrived], timeout: 10)
        XCTAssertEqual(keychain.accounts, [], "nothing is stored while the registration is unanswered")
        server.release(Self.route)
        _ = try await enrollment.value

        XCTAssertEqual(keychain.accounts, ["backupArchiveKey", "backupAuthKey", "backupId"])
        XCTAssertEqual(try keychain.get(.backupId), derived.backupId)
        XCTAssertEqual(try keychain.get(.backupAuthKey), derived.authKeyBytes)
        XCTAssertEqual(try keychain.get(.backupArchiveKey), derived.archiveKey)
        try Self.assertNoRecoveryKeyMaterial(in: keychain, key: key)

        let stored = try XCTUnwrap(BackupEnroller.storedKeys(in: keychain))
        XCTAssertEqual(stored.authPublicKey, derived.authPublicKey)
    }

    func testARefusedOrUnreachableRegistrationStoresNothing() async throws {
        let cases: [(RouteResponse, BackupEnrollmentFailure)] = [
            (.json(409, #"{"error":{"code":"BACKUP_EXISTS"}}"#), .refused),
            (.json(400, #"{"error":{"code":"VALIDATION_FAILED"}}"#), .refused),
            (.json(500, "{}"), .network),
            (.transportFailure, .network),
        ]
        for (response, failure) in cases {
            let server = RouteStubURLProtocol.makeServer()
            server.on(Self.route, response)
            let keychain = InMemoryKeychain()
            do {
                try await BackupEnroller(client: server.client, keychain: keychain)
                    .enroll(BackupKeysVectorTests.vectorKey())
                XCTFail("a \(response.status) registration must fail")
            } catch let error as BackupEnrollmentFailure {
                XCTAssertEqual(error, failure)
            }
            XCTAssertEqual(keychain.accounts, [], "status \(response.status)")
            XCTAssertNil(try BackupEnroller.storedKeys(in: keychain))
        }
    }

    func testAFailedKeychainWriteLeavesNoHalfWrittenBackup() async throws {
        let server = RouteStubURLProtocol.makeServer()
        server.on(Self.route, RouteResponse(status: 204, body: Data()))
        let keychain = FailingKeychain(failing: .backupArchiveKey)
        do {
            try await BackupEnroller(client: server.client, keychain: keychain)
                .enroll(BackupKeysVectorTests.vectorKey())
            XCTFail("the archive key write failed")
        } catch let error as BackupEnrollmentFailure {
            XCTAssertEqual(error, .keychainUnavailable)
        }
        XCTAssertEqual(server.requests(Self.route).count, 1)
        XCTAssertEqual(keychain.backing.accounts, [], "the id and auth key written before the failure are deleted")
    }

    func testASignedBackupRequestVerifiesOverItsOwnPathQueryAndBody() throws {
        let server = RouteStubURLProtocol.makeServer()
        let keys = try BackupKeys(recoveryKey: BackupKeysVectorTests.vectorKey())
        let body = Data(#"{"contentLength":5}"#.utf8)
        let request = try server.client.signedBackupRequest(
            .post,
            ["backups", "upload-url"],
            query: [URLQueryItem(name: "part", value: "1")],
            body: body,
            signer: BackupRequestSigner(keys: keys, now: { 1_700_000_000_000 })
        )
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(request.value(forHTTPHeaderField: BackupHeader.timestamp), "1700000000000")
        let url = try XCTUnwrap(request.url)
        XCTAssertEqual(MsgrClient.pathAndQuery(of: url), "/v1/backups/upload-url?part=1")
        let signature = try XCTUnwrap(request.value(forHTTPHeaderField: BackupHeader.signature).flatMap {
            Data(base64Encoded: $0)
        })
        let message = BackupRequestSigner.canonicalString(
            method: "POST",
            pathAndQuery: "/v1/backups/upload-url?part=1",
            timestamp: 1_700_000_000_000,
            body: body
        )
        XCTAssertTrue(try PublicKey(keys.authPublicKey).verifySignature(message: message, signature: signature))
    }

    /// The Keychain holds neither the 40 recovery-key bytes nor any spelling of the written key.
    private static func assertNoRecoveryKeyMaterial(
        in keychain: InMemoryKeychain,
        key: RecoveryKey,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let spellings = [key.encoded, key.grouped, key.encoded.uppercased(), key.grouped.uppercased()]
        for account in keychain.accounts {
            let stored = try XCTUnwrap(keychain.get(account: account), file: file, line: line)
            XCTAssertNotEqual(stored, key.value, account, file: file, line: line)
            XCTAssertNil(stored.range(of: key.value), account, file: file, line: line)
            for spelling in spellings {
                XCTAssertNil(stored.range(of: Data(spelling.utf8)), account, file: file, line: line)
            }
        }
    }
}
