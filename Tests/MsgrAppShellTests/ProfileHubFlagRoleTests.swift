import Foundation
import MsgrAPI
@testable import MsgrAppShell
import MsgrCore
import MsgrProtocol
import MsgrSecurity
import MsgrStorage
import XCTest

/// MSGR-33.7-IOS AC2 (the gate leg): which device publishes the account's screenshot flag is re-derived from the stored
/// credential's device id by the shell's `ProfileHub`, never taken on trust from a parameter or the idiom. A linked
/// device (an iPad's id is always >= 2) sends no `flagsCiphertext` key; the primary (device 1) sends its Block
/// screenshots setting, read from the SAME database the Privacy screen writes.
final class ProfileHubFlagRoleTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("HubFlag-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: XCTUnwrap(directory), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private struct Rig {
        let hub: ProfileHub
        let database: MsgrDatabase
        let server: RouteStubURLProtocol.Server
        let put = "PUT /v1/profile"
    }

    private func makeRig() throws -> Rig {
        let database = try MsgrDatabase.open(
            at: XCTUnwrap(directory).appendingPathComponent(MsgrDatabase.fileName),
            keychain: InMemoryKeychain()
        )
        let server = RouteStubURLProtocol.makeServer()
        for _ in 0 ..< 6 {
            server.on("PUT /v1/profile", RouteResponse(status: 204, body: Data()))
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RouteStubURLProtocol.self]
        let baseURL = try XCTUnwrap(URL(string: "https://\(server.host)"))
        let hub = ProfileHub(
            database: LaunchDatabase { () throws(MsgrStorageError) in database },
            baseURL: baseURL,
            session: URLSession(configuration: configuration)
        )
        return Rig(hub: hub, database: database, server: server)
    }

    private func sentBodies(_ rig: Rig) throws -> [[String: Any]] {
        try rig.server.requests(rig.put).map { request in
            try XCTUnwrap(
                JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any]
            )
        }
    }

    func testALinkedDeviceNeverSendsTheFlagKey() async throws {
        let rig = try makeRig()
        for deviceId in [2, 4] {
            let credential = DeviceCredential(aci: UUID().uuidString.lowercased(), deviceId: deviceId, password: "pw")
            let manager = try rig.hub.parts(for: credential).manager
            try await manager.save(name: ProfileName("Mara"), about: .empty, avatar: nil)
            let published = try await manager.publishFlagsIfNeeded()
            XCTAssertFalse(published, "device \(deviceId) published a flag")
        }
        let bodies = try sentBodies(rig)
        XCTAssertEqual(bodies.count, 2)
        for body in bodies {
            XCTAssertFalse(body.keys.contains("flagsCiphertext"), "a linked device sent flagsCiphertext")
        }
    }

    func testThePrimaryPublishesItsStoredBlockScreenshotsSetting() async throws {
        let rig = try makeRig()
        let credential = DeviceCredential(aci: UUID().uuidString.lowercased(), deviceId: 1, password: "pw")
        let parts = try rig.hub.parts(for: credential)
        let key = try XCTUnwrap(parts.profiles.localProfileKey())
        let preferences = PreferencesStore(database: rig.database)

        // The stored default is Block screenshots ON: the account does not allow screenshots.
        try await parts.manager.save(name: ProfileName("Mara"), about: .empty, avatar: nil)
        // The user switches it off on the primary; the publish re-reads the STORED setting.
        var stored = try preferences.read()
        stored.blockScreenshots = false
        try preferences.write(stored)
        let published = try await parts.manager.publishFlagsIfNeeded()
        XCTAssertTrue(published)

        let bodies = try sentBodies(rig)
        XCTAssertEqual(bodies.count, 2)
        let flags = bodies.map { body in
            (body["flagsCiphertext"] as? String).flatMap { ProfileCipher.openFlags($0, profileKey: key) }?
                .screenshotsAllowed
        }
        XCTAssertEqual(flags, [false, true])
    }

    func testTheRoleDerivationReadsTheDeviceIdAndNothingElse() throws {
        let rig = try makeRig()
        let preferences = PreferencesStore(database: rig.database)
        func isPrimary(_ deviceId: Int) -> Bool {
            let credential = DeviceCredential(aci: "A", deviceId: deviceId, password: "pw")
            if case .primary = ProfileHub.flagRole(for: credential, preferences: preferences) {
                return true
            }
            return false
        }
        XCTAssertTrue(isPrimary(1))
        XCTAssertFalse(isPrimary(2))
        XCTAssertFalse(isPrimary(4))
    }
}
