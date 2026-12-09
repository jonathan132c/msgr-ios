import Foundation
import LibSignalClient
import MsgrAPI
@testable import MsgrAppShell
import MsgrCore
import MsgrProtocol
import MsgrRegistration
import MsgrSecurity
import MsgrStorage
import XCTest

/// MSGR-32.2-IOS AC3 / AC4 over the production link flow with a stubbed API: the link screen's model, the real
/// `NewDeviceProvisioner`, the shell's `LiveDeviceLinkExchange` → MsgrRegistration's `DeviceLinkExchange` →
/// `PUT /v1/devices/link` on `RouteStubURLProtocol`, an in-memory Keychain and a real encrypted database. An answer for
/// another account (or device 1, or the 5-device limit) leaves NO linked credential and no profile key; a matching
/// answer stores everything and reaches ready-for-initial-sync.
@MainActor
final class DeviceLinkFlowTests: XCTestCase {
    private static let route = "PUT /v1/devices/link"

    @MainActor
    private struct Rig {
        let server: RouteStubURLProtocol.Server
        let keychain: InMemoryKeychain
        let database: MsgrDatabase
        let connector: FakeProvisioningConnector
        let model: DeviceLinkModel
        let linked: LinkedLog
        let identity = IdentityKeyPair.generate()

        var credentialStore: CredentialStore {
            CredentialStore(keychain: keychain)
        }

        func assertNoLinkedCredential(line: UInt = #line) throws {
            for item in [KeychainItem.deviceCredential, .identityKeyPair, .registrationId] {
                XCTAssertNil(try keychain.get(item), "\(item) is stored", line: line)
            }
            XCTAssertEqual(credentialStore.launchState(), .needsRegistration, line: line)
            XCTAssertNil(try ProfileStore(database: database).localProfileKey(), "a profile key is stored", line: line)
            XCTAssertTrue(linked.credentials.isEmpty, "the shell installed a registration", line: line)
        }
    }

    private func rig(_ response: RouteResponse) throws -> Rig {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("device-link-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let keychain = InMemoryKeychain()
        let database = try MsgrDatabase.open(at: root.appendingPathComponent(MsgrDatabase.fileName), keychain: keychain)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let server = RouteStubURLProtocol.makeServer()
        server.on(Self.route, response)
        let launch = LaunchDatabase { () throws(MsgrStorageError) in database }
        let exchange = try LiveDeviceLinkExchange(
            exchange: DeviceLinkExchange(
                client: server.client, credentialStore: CredentialStore(keychain: keychain),
                deviceName: XCTUnwrap(DeviceName("iPad"))
            ),
            database: launch
        )
        let connector = FakeProvisioningConnector()
        let linked = LinkedLog()
        let model = DeviceLinkModel(
            connector: connector, provisioner: NewDeviceProvisioner(), exchange: exchange,
            sleep: { _ in try await Task.sleep(for: .seconds(3600)) },
            onLinked: { linked.credentials.append($0) }
        )
        return Rig(
            server: server,
            keychain: keychain,
            database: database,
            connector: connector,
            model: model,
            linked: linked
        )
    }

    /// Starts the screen and lets the "phone" seal its production envelope for the QR's key.
    private func deliverEnvelope(_ rig: Rig) async throws {
        rig.model.start()
        await awaitLinkState("the QR shows") { DeviceLinkTestSupport.code(rig.model) != nil }
        let code = try XCTUnwrap(DeviceLinkTestSupport.code(rig.model))
        let body = try DeviceLinkTestSupport.sealed(for: code.publicKey, identity: rig.identity)
        try XCTUnwrap(rig.connector.channels.first).complete(.success(body))
    }

    private func failed(_ rig: Rig) async {
        await awaitLinkState("linking failed") {
            if case .failed = rig.model.state {
                return true
            }
            return false
        }
    }

    // MARK: - AC3

    func testAnAnswerForAnotherAccountFailsAndTheKeychainHoldsNoLinkedCredential() async throws {
        let rig = try rig(.json(200, #"{"aci":"00000000-0000-4000-8000-000000000009","deviceId":3}"#))

        try await deliverEnvelope(rig)
        await failed(rig)

        XCTAssertEqual(rig.model.state, .failed(.refused))
        try rig.assertNoLinkedCredential()
        let puts = rig.server.requests(Self.route)
        XCTAssertEqual(puts.count, 1, "the code was spent exactly once")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(puts.first?.httpBody)) as? [String: Any])
        XCTAssertEqual(body["linkCode"] as? String, DeviceLinkTestSupport.linkCode)
        XCTAssertTrue(registrationIdRange.contains(body["registrationId"] as? Int ?? 0))
        let device = try XCTUnwrap(body["device"] as? [String: String])
        XCTAssertEqual(device["password"]?.count, 44)
        XCTAssertFalse(device["name"]?.isEmpty ?? true)
    }

    func testAMatchingAnswerStoresTheCredentialAndReachesReadyForInitialSync() async throws {
        let rig = try rig(.json(200, #"{"aci":"\#(DeviceLinkTestSupport.aci.uppercased())","deviceId":3}"#))

        try await deliverEnvelope(rig)
        await awaitLinkState("ready for initial sync") {
            if case .readyForInitialSync = rig.model.state {
                return true
            }
            return false
        }

        guard case let .readyForInitialSync(credential) = rig.model.state else { return XCTFail("not linked") }
        XCTAssertEqual(credential.deviceId, 3)
        XCTAssertEqual(credential.aci, DeviceLinkTestSupport.aci)
        XCTAssertEqual(rig.credentialStore.launchState(), .registered(credential))
        XCTAssertEqual(try rig.keychain.get(.identityKeyPair), rig.identity.serialize(), "the phone's identity")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(
            with: XCTUnwrap(rig.server.requests(Self.route).first?.httpBody)
        ) as? [String: Any])
        XCTAssertEqual(
            try rig.keychain.get(.registrationId).flatMap { String(bytes: $0, encoding: .utf8) },
            (body["registrationId"] as? Int).map(String.init)
        )
        XCTAssertEqual(try ProfileStore(database: rig.database).localProfileKey(), DeviceLinkTestSupport.profileKey)
        XCTAssertEqual(rig.linked.credentials, [credential], "the shell's ONE install got the stored credential")
    }

    func testDeviceOneIsRefusedWithNothingStored() async throws {
        let rig = try rig(.json(200, #"{"aci":"\#(DeviceLinkTestSupport.aci)","deviceId":1}"#))
        try await deliverEnvelope(rig)
        await failed(rig)
        XCTAssertEqual(rig.model.state, .failed(.refused))
        try rig.assertNoLinkedCredential()
    }

    // MARK: - AC4

    func testTheDeviceLimitShowsItsCopyAndLeavesNoPartialStore() async throws {
        let rig = try rig(.json(409, #"{"error":{"code":"DEVICE_LIMIT","message":"m","requestId":"r"}}"#))

        try await deliverEnvelope(rig)
        await failed(rig)

        XCTAssertEqual(rig.model.state, .failed(.deviceLimit))
        XCTAssertEqual(DeviceLinkPresenter.status(rig.model.state), "This account already has 5 linked devices")
        try rig.assertNoLinkedCredential()
    }
}

/// libsignal's registration id range, as `RegistrationMaterial` draws it (1 … 16380).
private let registrationIdRange = 1 ... 16380
