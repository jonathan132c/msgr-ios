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

/// MSGR-32.2-IOS AC5: once linked, the iPad's prekeys upload under the LINKED device id through the existing prekey
/// code path — the credential the link stored is read back by the launch check (`CredentialStore.launchState`, the
/// read `ShellView` routes on), handed to the same `AppEnvironment.makePreKeySetup` a registered phone uses, and its
/// `PreKeyManager` sends `PUT /v1/keys` with Basic auth `<aci>.3:<password>` and the PHONE's identity key. No second
/// uploader exists: no other source issues that route.
@MainActor
final class LinkedPreKeyUploadTests: XCTestCase {
    /// An `AppEnvironment` over an in-memory Keychain, a temp encrypted database and `server` (its own clients use the
    /// shared session, so the stub is registered for this test only).
    private func environment(
        _ server: RouteStubURLProtocol.Server
    ) throws -> (environment: AppEnvironment, launch: LaunchDatabase) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("linked-prekeys-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let keychain = InMemoryKeychain()
        let database = try MsgrDatabase.open(at: root.appendingPathComponent(MsgrDatabase.fileName), keychain: keychain)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        URLProtocol.registerClass(RouteStubURLProtocol.self)
        addTeardownBlock { URLProtocol.unregisterClass(RouteStubURLProtocol.self) }
        let launch = LaunchDatabase { () throws(MsgrStorageError) in database }
        let environment = AppEnvironment(
            baseURL: server.client.baseURL, keychain: keychain, database: launch,
            preferences: PrivacyPreferencesCache(database: launch),
            profiles: ProfileHub(database: launch, baseURL: server.client.baseURL),
            attachmentStore: EncryptedAttachmentStore(root: root.appendingPathComponent("attachments")),
            attachmentTransport: URLSessionAttachmentTransport()
        )
        return (environment, launch)
    }

    func testALinkedIPadUploadsItsPrekeysUnderTheLinkedDeviceIdThroughTheSharedSetup() async throws {
        let server = RouteStubURLProtocol.makeServer()
        server.on("PUT /v1/devices/link", .json(200, #"{"aci":"\#(DeviceLinkTestSupport.aci)","deviceId":3}"#))
        server.on("PUT /v1/keys", .json(200, "{}"))
        let (environment, launch) = try environment(server)

        // Link through the production exchange, as the link screen does.
        let phoneIdentity = IdentityKeyPair.generate()
        let provisioner = NewDeviceProvisioner()
        let code = provisioner.begin(address: "AAAAAAAAAAAAAAAAAAAAAA")
        let validated = try provisioner.receive(
            DeviceLinkTestSupport.sealed(for: code.publicKey, identity: phoneIdentity), at: code.address
        )
        let exchange = try LiveDeviceLinkExchange(
            exchange: DeviceLinkExchange(
                client: environment.registrationClient, credentialStore: environment.credentialStore,
                deviceName: XCTUnwrap(DeviceName("iPad"))
            ),
            database: launch
        )
        let linked = try await exchange.link(validated)

        // The launch check reads it back; the SAME prekey setup a phone gets runs for it.
        guard case let .registered(credential) = environment.credentialStore.launchState() else {
            return XCTFail("the linked credential does not route as registered")
        }
        XCTAssertEqual(credential, linked)
        let setup = try XCTUnwrap(environment.makePreKeySetup(credential: credential))
        setup.start()
        await setup.waitForCurrentRun()

        XCTAssertEqual(setup.state, .ready)
        let upload = try XCTUnwrap(server.requests("PUT /v1/keys").first, "no prekey upload was sent")
        let authorization = try XCTUnwrap(upload.value(forHTTPHeaderField: "Authorization"))
        let decoded = try XCTUnwrap(Data(base64Encoded: String(authorization.dropFirst("Basic ".count))))
        XCTAssertEqual(
            String(bytes: decoded, encoding: .utf8),
            "\(DeviceLinkTestSupport.aci).3:\(linked.password)",
            "the upload carries the linked device id 3"
        )
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(upload.httpBody)) as? [String: Any])
        XCTAssertEqual(
            (body["identityKey"] as? String).flatMap { Data(base64Encoded: $0) },
            phoneIdentity.publicKey.serialize(),
            "the upload is signed under the phone's identity"
        )
    }

    /// A linked iPad never claims a username (the phone owns it): the onboarding gate reads "not needed" for a linked
    /// credential (deviceId >= 2) on a database that holds no username, while a phone's device 1 on the same database
    /// still gets onboarding. The launch memo is the process's standard defaults, so it is cleared around the test.
    func testALinkedIPadSkipsOnboardingButAPhoneStillGetsIt() async throws {
        let memo = DefaultsOnboardingLaunchMemo()
        memo.clear()
        addTeardownBlock { memo.clear() }
        let (environment, _) = try environment(RouteStubURLProtocol.makeServer())

        let linked = DeviceCredential(aci: DeviceLinkTestSupport.aci, deviceId: 3, password: "linked-password")
        let linkedGate = environment.makeOnboarding(credential: linked, privacy: nil)
        await linkedGate.resolve()
        guard case .finished = linkedGate.phase else {
            return XCTFail("a linked iPad was offered the username claim")
        }

        memo.clear()
        let phone = DeviceCredential(aci: DeviceLinkTestSupport.aci, deviceId: 1, password: "phone-password")
        let phoneGate = environment.makeOnboarding(credential: phone, privacy: nil)
        await phoneGate.resolve()
        guard case .onboarding = phoneGate.phase else {
            return XCTFail("a phone without a username skipped onboarding")
        }
    }

    /// One uploader: only `PreKeyManager` (through `MsgrClient.uploadPreKeys`) issues `PUT /keys` in the app.
    func testNoSecondPrekeyUploaderExists() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources")
        let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        var callers: [String] = []
        for case let file as URL in enumerator where file.pathExtension == "swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            if text.contains(".uploadPreKeys(") {
                callers.append(file.lastPathComponent)
            }
        }
        XCTAssertEqual(callers, ["PreKeyManager.swift"])
    }
}
