import Foundation
import LibSignalClient
import MsgrAPI
import MsgrCore
@testable import MsgrRegistration
import MsgrSecurity
import XCTest

/// MSGR-32.2-IOS: the new device spends the link code with `PUT /v1/devices/link` and stores NOTHING until the answer
/// is validated — the aci must be the envelope's and the device id a linked one (>= 2). 409, 410, a transport failure,
/// another account's answer and device 1 each leave the Keychain and the profile store empty; a match stores the
/// profile key, then identity, registration id and the credential LAST.
/// The profile spy's scripted rollback failure.
private struct RestoreFailedError: Error {}

final class DeviceLinkExchangeTests: XCTestCase {
    private static let aci = "5f2a9c3e-0b1d-4e6f-8a7b-9c0d1e2f3a4b"
    private static let route = "PUT /v1/devices/link"
    private static let linkCode = String(repeating: "Lk_-", count: 10) + "abc"

    private final class ProfileSpy: @unchecked Sendable {
        private let lock = NSLock()
        private var events: [String] = []
        var stored: Data?
        var failsRestore = false

        var log: [String] {
            lock.withLock { events }
        }

        /// Adopts `key` and returns the key it replaced, like `ProfileStore.adoptLinkedProfileKey`.
        func save(_ key: Data) -> Data? {
            lock.withLock {
                events.append("profileKey")
                let previous = stored
                stored = key
                return previous
            }
        }

        func record(_ event: String) {
            lock.withLock { events.append(event) }
        }

        func restore(_ previous: Data?) throws {
            try lock.withLock {
                events.append("restore")
                if failsRestore {
                    throw RestoreFailedError()
                }
                stored = previous
            }
        }
    }

    /// Records every `set` in order (and fails the `failingAccount` one), backed by an in-memory store.
    private final class OrderKeychain: KeychainStoring, @unchecked Sendable {
        let backing = InMemoryKeychain()
        private let lock = NSLock()
        private var order: [String] = []
        private let failingAccount: String?
        private let profile: ProfileSpy

        init(profile: ProfileSpy, failingAccount: String? = nil) {
            self.profile = profile
            self.failingAccount = failingAccount
        }

        var writes: [String] {
            lock.withLock { order }
        }

        func set(_ data: Data, account: String) throws(KeychainError) {
            lock.withLock { order.append(account) }
            profile.record(account)
            if account == failingAccount {
                throw .unexpectedStatus(-25300)
            }
            try backing.set(data, account: account)
        }

        func get(account: String) throws(KeychainError) -> Data? {
            try backing.get(account: account)
        }

        func delete(account: String) throws(KeychainError) {
            try backing.delete(account: account)
        }
    }

    private struct Rig {
        let server: RouteStubURLProtocol.Server
        let keychain: OrderKeychain
        let profile: ProfileSpy
        let identity: IdentityKeyPair
        let exchange: DeviceLinkExchange

        func link(
            profileKey: Data? = Data(repeating: 0x5A, count: 32)
        ) async throws(DeviceLinkExchangeFailure) -> DeviceCredential {
            let account = LinkedAccount(
                aci: DeviceLinkExchangeTests.aci.uppercased(),
                identityKeyPair: identity.serialize(),
                linkCode: DeviceLinkExchangeTests.linkCode,
                profileKey: profileKey
            )
            let profile = profile
            return try await exchange.link(
                account,
                saveProfileKey: { profile.save($0) },
                restoreProfileKey: { try profile.restore($0) }
            )
        }

        func assertNothingStored(line: UInt = #line) {
            for item in [KeychainItem.deviceCredential, .identityKeyPair, .registrationId] {
                XCTAssertNil(try keychain.backing.get(item), "\(item) was stored", line: line)
            }
            XCTAssertNil(profile.stored, "the profile key was stored", line: line)
            XCTAssertEqual(CredentialStore(keychain: keychain).launchState(), .needsRegistration, line: line)
        }
    }

    private func rig(_ responses: RouteResponse..., failingAccount: String? = nil) throws -> Rig {
        let server = RouteStubURLProtocol.makeServer()
        for response in responses {
            server.on(Self.route, response)
        }
        let profile = ProfileSpy()
        let keychain = OrderKeychain(profile: profile, failingAccount: failingAccount)
        let name = try XCTUnwrap(DeviceName("iPad"))
        return Rig(
            server: server, keychain: keychain, profile: profile, identity: IdentityKeyPair.generate(),
            exchange: DeviceLinkExchange(
                client: server.client,
                credentialStore: CredentialStore(keychain: keychain),
                deviceName: name
            )
        )
    }

    private func assertFails(_ rig: Rig, with failure: DeviceLinkExchangeFailure, line: UInt = #line) async {
        do {
            _ = try await rig.link()
            XCTFail("linked instead of \(failure)", line: line)
        } catch {
            XCTAssertEqual(error, failure, line: line)
        }
        rig.assertNothingStored(line: line)
    }

    func testAMatchingAnswerStoresTheProfileKeyThenTheRegistrationWithTheCredentialLast() async throws {
        let rig = try rig(.json(200, #"{"aci":"\#(Self.aci.uppercased())","deviceId":3}"#))

        let credential = try await rig.link()

        XCTAssertEqual(credential.aci, Self.aci)
        XCTAssertEqual(credential.deviceId, 3)
        XCTAssertEqual(rig.profile.stored, Data(repeating: 0x5A, count: 32))
        XCTAssertEqual(rig.keychain.writes, ["identityKeyPair", "registrationId", "deviceCredential"])
        XCTAssertEqual(
            rig.profile.log,
            ["profileKey", "identityKeyPair", "registrationId", "deviceCredential"],
            "the profile key lands before the credential commit"
        )
        XCTAssertEqual(CredentialStore(keychain: rig.keychain).launchState(), .registered(credential))
        XCTAssertEqual(try rig.keychain.backing.get(.identityKeyPair), rig.identity.serialize())

        let request = try XCTUnwrap(rig.server.requests(Self.route).first)
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(body["linkCode"] as? String, Self.linkCode)
        let registrationId = try XCTUnwrap(body["registrationId"] as? Int)
        XCTAssertTrue(RegistrationMaterial.registrationIdRange.contains(registrationId))
        XCTAssertEqual(
            try rig.keychain.backing.get(.registrationId).flatMap { String(bytes: $0, encoding: .utf8) },
            String(registrationId)
        )
        let device = try XCTUnwrap(body["device"] as? [String: String])
        XCTAssertEqual(device["password"]?.count, 44, "32 random bytes, base64")
        XCTAssertEqual(device["password"], credential.password)
        let name = try XCTUnwrap(device["name"])
        XCTAssertEqual(
            try DeviceNameCipher.decrypt(name, identityKeyPair: rig.identity),
            "iPad",
            "the name is sealed under the phone's identity, so the phone can read it"
        )
    }

    func testNoProfileKeyMeansNoProfileWrite() async throws {
        let rig = try rig(.json(200, #"{"aci":"\#(Self.aci)","deviceId":2}"#))
        _ = try await rig.link(profileKey: nil)
        XCTAssertEqual(rig.profile.log, ["identityKeyPair", "registrationId", "deviceCredential"])
        XCTAssertNil(rig.profile.stored)
    }

    func testAnAnswerForAnotherAccountStoresNothing() async throws {
        try await assertFails(
            rig(.json(200, #"{"aci":"00000000-0000-4000-8000-000000000009","deviceId":3}"#)), with: .aciMismatch
        )
    }

    func testDeviceOneIsNotALinkedDevice() async throws {
        try await assertFails(rig(.json(200, #"{"aci":"\#(Self.aci)","deviceId":1}"#)), with: .invalidResponse)
    }

    func testTheDeviceLimitStoresNothing() async throws {
        let body = #"{"error":{"code":"DEVICE_LIMIT","message":"m","requestId":"r"}}"#
        try await assertFails(rig(.json(409, body)), with: .deviceLimit)
    }

    func testASpentOrUnknownCodeStoresNothing() async throws {
        for (status, code) in [(410, "LINK_CODE_USED"), (410, "LINK_CODE_EXPIRED"), (404, "LINK_CODE_NOT_FOUND")] {
            let body = #"{"error":{"code":"\#(code)","message":"m","requestId":"r"}}"#
            try await assertFails(rig(.json(status, body)), with: .codeRefused)
        }
    }

    func testAnUnansweredRequestStoresNothing() async throws {
        try await assertFails(rig(.json(500, "{}")), with: .network)
        try await assertFails(rig(), with: .network) // unscripted: the request never gets an answer
    }

    func testAFailedCredentialWriteRollsBackTheProfileKey() async throws {
        let rig = try rig(.json(200, #"{"aci":"\#(Self.aci)","deviceId":3}"#), failingAccount: "deviceCredential")
        do {
            _ = try await rig.link()
            XCTFail("linked although the Keychain refused the credential")
        } catch {
            XCTAssertEqual(error, .couldNotSave)
        }
        XCTAssertEqual(
            rig.profile.log, ["profileKey", "identityKeyPair", "registrationId", "deviceCredential", "restore"]
        )
        rig.assertNothingStored()
    }

    /// The rollback puts back the key the adoption replaced, not an empty row.
    func testTheRollbackRestoresTheKeyTheAdoptionReplaced() async throws {
        let rig = try rig(.json(200, #"{"aci":"\#(Self.aci)","deviceId":3}"#), failingAccount: "deviceCredential")
        let earlier = Data(repeating: 0x01, count: 32)
        rig.profile.stored = earlier
        do {
            _ = try await rig.link()
            XCTFail("linked although the Keychain refused the credential")
        } catch {
            XCTAssertEqual(error, .couldNotSave)
        }
        XCTAssertEqual(rig.profile.stored, earlier, "the earlier key is back, not deleted")
    }

    /// A rollback that itself fails is reported as `.couldNotRollBack`, never as a clean `.couldNotSave`.
    func testAFailedRollbackIsReportedNotSwallowed() async throws {
        let rig = try rig(.json(200, #"{"aci":"\#(Self.aci)","deviceId":3}"#), failingAccount: "deviceCredential")
        rig.profile.failsRestore = true
        do {
            _ = try await rig.link()
            XCTFail("linked although the Keychain refused the credential")
        } catch {
            XCTAssertEqual(error, .couldNotRollBack)
        }
        XCTAssertEqual(rig.profile.log.last, "restore")
        XCTAssertEqual(CredentialStore(keychain: rig.keychain).launchState(), .needsRegistration)
    }

    func testAnIdentityThatDoesNotDeserializeSendsNothing() async throws {
        let rig = try rig(.json(200, #"{"aci":"\#(Self.aci)","deviceId":3}"#))
        do {
            _ = try await rig.exchange.link(
                LinkedAccount(aci: Self.aci, identityKeyPair: Data([0]), linkCode: Self.linkCode, profileKey: nil),
                saveProfileKey: { _ in nil }, restoreProfileKey: { _ in }
            )
            XCTFail("linked with a broken identity")
        } catch {
            XCTAssertEqual(error, .invalidIdentity)
        }
        XCTAssertTrue(rig.server.requests.isEmpty)
        let account = LinkedAccount(aci: "A", identityKeyPair: Data(), linkCode: "c", profileKey: nil)
        XCTAssertEqual(String(describing: account), "LinkedAccount(<redacted>)")
    }

    /// MSGR-11.239-IOS: `dump` walks the mirror, not `description`, so the account printed its aci, link code and keys.
    func testALinkedAccountNeverDumpsItsSecrets() {
        let identity = Data(repeating: 0x42, count: 69)
        let profileKey = Data(repeating: 0x5A, count: 32)
        let account = LinkedAccount(
            aci: Self.aci, identityKeyPair: identity, linkCode: Self.linkCode, profileKey: profileKey
        )

        var dumped = ""
        dump(account, to: &dumped)
        for secret in [Self.aci, Self.linkCode, identity.base64EncodedString(), profileKey.base64EncodedString()] {
            XCTAssertFalse(dumped.contains(secret), "the dump printed a secret")
        }
        XCTAssertTrue(Mirror(reflecting: account).children.isEmpty)
        XCTAssertEqual(String(reflecting: account), "LinkedAccount(<redacted>)")
    }
}
