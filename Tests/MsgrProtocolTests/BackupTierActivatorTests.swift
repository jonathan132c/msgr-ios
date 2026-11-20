import Foundation
import MsgrAPI
import MsgrCore
import MsgrProtocol
import MsgrStorage
import XCTest

@MainActor
final class BackupTierActivatorTests: XCTestCase {
    func testTierActivationCannotReplaceProviderDuringRun() async throws {
        let fixture = try BackupPaidFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let path = "/media/" + BackupPaidFixture.ids[0]
        let arrived = expectation(description: "paid run owns the provider while its media acknowledgement is held")
        fixture.server.hold(path) { arrived.fulfill() }
        defer { fixture.server.release(path) }
        let run = Task { try await fixture.runner().run() }
        await fulfillment(of: [arrived], timeout: 5)
        let before = try PreferencesStore(database: fixture.database).readBackupSetup()
        do {
            _ = try await BackupEnroller(client: fixture.server.client, keychain: fixture.keychain)
                .activateTier(.free) { _ in XCTFail("concurrent activation reached persistence") }
            XCTFail("tier activation changed an in-flight backup's provider")
        } catch { XCTAssertEqual(error, .refused) }
        XCTAssertEqual(try PreferencesStore(database: fixture.database).readBackupSetup(), before)
        XCTAssertFalse(fixture.server.requests.contains { $0.url?.path() == "/v1/backups/tier" })
        fixture.server.release(path)
        _ = try await run.value
    }

    func testRunningCannotStartDuringTierActivation() async throws {
        let fixture = try BackupPaidFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let preferences = PreferencesStore(database: fixture.database)
        let previous = try preferences.readBackupSetup()
        fixture.server.tier(granted: "free")
        let arrived = expectation(description: "signed tier activation is held before provider confirmation")
        fixture.server.hold("/v1/backups/tier") { arrived.fulfill() }
        defer { fixture.server.release("/v1/backups/tier") }
        let activation = Task {
            try await BackupEnroller(client: fixture.server.client, keychain: fixture.keychain)
                .activateTier(.free) { granted in
                    try preferences.writeBackupSetup(StoredBackupSetup(
                        state: previous.state, tierIntent: .free, activeTier: granted
                    ))
                }
        }
        await fulfillment(of: [arrived], timeout: 5)
        XCTAssertEqual(try preferences.readBackupSetup(), previous)
        do {
            try await fixture.runner().run()
            XCTFail("backup started before provider confirmation")
        } catch { XCTAssertEqual(error, .busy) }
        XCTAssertEqual(fixture.server.mediaPuts.count, 0)
        XCTAssertNil(fixture.server.uploaded["/archive"])
        fixture.server.release("/v1/backups/tier")
        let granted = try await activation.value
        XCTAssertEqual(granted, .free)
        XCTAssertEqual(try preferences.readBackupSetup().activeTier, .free)
    }

    func testTierActivationUsesGrantedTierAndPreservesPreviousStateOnFailure() async throws {
        let fixture = try BackupPaidFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let preferences = PreferencesStore(database: fixture.database)
        let enroller = BackupEnroller(client: fixture.server.client, keychain: fixture.keychain)
        fixture.server.tier(granted: "free")
        let granted = try await enroller.activateTier(.paid) { tier in
            try preferences.writeBackupSetup(StoredBackupSetup(
                state: .pendingFirstBackup, tierIntent: .paid, activeTier: tier
            ))
        }
        XCTAssertEqual(granted, .free)
        let previous = try preferences.readBackupSetup()
        XCTAssertEqual(previous.activeTier, .free)
        XCTAssertEqual(previous.tierIntent, .paid)
        fixture.server.tier(status: 403)
        do {
            _ = try await enroller.activateTier(.paid) { _ in XCTFail("denial reached persistence") }
            XCTFail("denial accepted")
        } catch { XCTAssertEqual(error, .network) }
        XCTAssertEqual(try preferences.readBackupSetup(), previous)
        for invalid in ["trial", ""] {
            fixture.server.tier(granted: invalid)
            do {
                _ = try await enroller.activateTier(.paid) { _ in XCTFail("malformed tier reached persistence") }
                XCTFail("unknown tier accepted")
            } catch { XCTAssertEqual(error, .network) }
        }
        fixture.server.fail("/v1/backups/tier")
        do {
            _ = try await enroller.activateTier(.paid) { _ in XCTFail("failure reached persistence") }
            XCTFail("failed request accepted")
        } catch { XCTAssertEqual(error, .network) }
        XCTAssertEqual(try preferences.readBackupSetup(), previous)
        XCTAssertNil(try preferences.readBackupLastSuccess())
        XCTAssertEqual(fixture.server.mediaPuts.count, 0)
        let offline = RouteStubURLProtocol.makeServer()
        offline.on("PUT /v1/backups/tier", .transportFailure)
        do {
            _ = try await BackupTierActivator(client: offline.client).activate(.paid, keys: fixture.keys)
            XCTFail("transport failure accepted")
        } catch { XCTAssertEqual(error, .network) }
        XCTAssertEqual(try preferences.readBackupSetup(), previous)
    }

    func testVerifyingServerRejectsWrongSignatureAndStaleTimestamp() async throws {
        let fixture = try BackupPaidFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let stale = BackupRequestSigner(keys: fixture.keys, now: { 1 })
        do {
            _ = try await fixture.server.client.setBackupTier(.paid, signer: stale)
            XCTFail("stale signature accepted")
        } catch { XCTAssertEqual(error, .unauthorized) }
        struct WrongSignature: BackupRequestSigning {
            let keys: BackupKeys
            func signedHeaders(method _: String, pathAndQuery _: String, body _: Data) throws -> [String: String] {
                [
                    BackupHeader.id: keys.backupId.base64EncodedString(),
                    BackupHeader.timestamp: String(Int64(Date().timeIntervalSince1970 * 1000)),
                    BackupHeader.signature: Data(count: 64).base64EncodedString(),
                ]
            }
        }
        do {
            _ = try await fixture.server.client.setBackupTier(.paid, signer: WrongSignature(keys: fixture.keys))
            XCTFail("invalid signature accepted")
        } catch { XCTAssertEqual(error, .unauthorized) }
    }
}
