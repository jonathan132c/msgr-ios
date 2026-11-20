import CryptoKit
import Foundation
import GRDB
import MsgrAPI
import MsgrCore
import MsgrProtocol
@testable import MsgrStorage
import XCTest

@MainActor
final class BackupPaidSourceTests: XCTestCase {
    private struct RelayTransport: AttachmentObjectTransport {
        let download: URLSessionAttachmentTransport
        let upload: URLSessionAttachmentTransport

        func get(from url: URL) async throws(MsgrAPIError) -> URL {
            try await download.get(from: url)
        }

        func put(fileAt file: URL, to url: URL, headers: [String: String]) async throws(MsgrAPIError) {
            try await upload.put(fileAt: file, to: url, headers: headers)
        }
    }

    private func relay(
        _ fixture: BackupPaidFixture, ciphertext: Data, digest: Data
    ) throws -> RouteStubURLProtocol.Server {
        let server = RouteStubURLProtocol.makeServer(
            credential: DeviceCredential(aci: BackupPaidFixture.localAci, deviceId: 1, password: "relay-device")
        )
        let id = BackupPaidFixture.ids[0]
        let url = server.client.baseURL.appendingPathComponent("media")
        server.on("GET /v1/attachments/\(id)/download-url", .json(200, "{\"downloadUrl\":\"\(url)\"}"))
        server.on("GET /media", RouteResponse(status: 200, body: ciphertext))
        try fixture.database.queue.write { db in
            try db.execute(sql: """
            UPDATE attachments SET local_file = NULL, file_key = NULL, file_nonce = NULL,
                transport_key = ?, transport_nonce = ?, digest = ? WHERE remote_id = ?
            """, arguments: [Data(repeating: 0x11, count: 32), Data(repeating: 0x22, count: 12), digest, id])
        }
        try PreferencesStore(database: fixture.database).recordBackupSuccess(at: 42)
        return server
    }

    private func transport(_ fixture: BackupPaidFixture, relay: RouteStubURLProtocol.Server) -> RelayTransport {
        RelayTransport(
            download: URLSessionAttachmentTransport(session: relay.session),
            upload: URLSessionAttachmentTransport(session: fixture.server.session)
        )
    }

    private func assertNoCompletedBackup(_ fixture: BackupPaidFixture) throws {
        let store = BackupMediaStore(database: fixture.database)
        for id in BackupPaidFixture.ids {
            XCTAssertNil(try store.completion(backupID: fixture.keys.backupId, attachmentID: id))
        }
        XCTAssertEqual(fixture.server.mediaPuts.count, 0)
        XCTAssertNil(fixture.server.uploaded["/archive"])
        XCTAssertEqual(try PreferencesStore(database: fixture.database).readBackupLastSuccess(), 42)
        let work = fixture.root.appendingPathComponent("work")
        if FileManager.default.fileExists(atPath: work.path) {
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: work.path), [])
        }
    }

    func testDownloadTransportFailureRemainsRetryable() async throws {
        let fixture = try BackupPaidFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let ciphertext = try AttachmentCipher.seal(
            BackupPaidFixture.plaintexts[0], key: Data(repeating: 0x11, count: 32),
            nonce: Data(repeating: 0x22, count: 12)
        )
        let relay = try relay(fixture, ciphertext: ciphertext, digest: Data(SHA256.hash(data: ciphertext)))
        relay.replace("GET /media", .transportFailure)
        do {
            try await fixture.runner(
                attachmentClient: relay.client, mediaTransport: transport(fixture, relay: relay)
            ).run()
            XCTFail("download transport failure completed the backup")
        } catch { XCTAssertEqual(error, .uploadFailed) }
        try assertNoCompletedBackup(fixture)
        relay.replace("GET /media", RouteResponse(status: 200, body: ciphertext))
        try await fixture.runner(attachmentClient: relay.client, mediaTransport: transport(fixture, relay: relay)).run()
        XCTAssertEqual(fixture.server.mediaPuts.count, 2)
        XCTAssertNotNil(fixture.server.uploaded["/archive"])
        XCTAssertEqual(relay.requests("GET /media").count, 2)
        XCTAssertTrue(relay.requests("GET /media").allSatisfy {
            $0.value(forHTTPHeaderField: "Authorization") == nil
        })
        XCTAssertTrue(relay.requests("GET /v1/attachments/\(BackupPaidFixture.ids[0])/download-url").allSatisfy {
            $0.value(forHTTPHeaderField: "Authorization") != nil
        })
    }

    func testDownloadedCiphertextAuthenticationFailureStopsBackup() async throws {
        for mismatchedDigest in [true, false] {
            let fixture = try BackupPaidFixture()
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            var ciphertext = try AttachmentCipher.seal(
                BackupPaidFixture.plaintexts[0], key: Data(repeating: 0x11, count: 32),
                nonce: Data(repeating: 0x22, count: 12)
            )
            // One response fails the transport digest; the other passes it and fails the AEAD tag.
            ciphertext[ciphertext.count - 1] ^= 1
            let digest = mismatchedDigest ? Data(count: 32) : Data(SHA256.hash(data: ciphertext))
            let relay = try relay(fixture, ciphertext: ciphertext, digest: digest)
            do {
                try await fixture.runner(
                    attachmentClient: relay.client, mediaTransport: transport(fixture, relay: relay)
                ).run()
                XCTFail("downloaded corrupt ciphertext completed the backup")
            } catch { XCTAssertEqual(error, .uploadFailed) }
            XCTAssertEqual(relay.requests("GET /media").count, 1, "download did not reach its successful response")
            try assertNoCompletedBackup(fixture)
        }
    }

    private struct Download: AttachmentObjectTransport {
        let file: URL
        let bytes: Data
        let fails: Bool

        func get(from _: URL) async throws(MsgrAPIError) -> URL {
            if fails {
                throw .transport(URLError(.networkConnectionLost))
            }
            do { try bytes.write(to: file) } catch { throw .transport(URLError(.cannotWriteToFile)) }
            return file
        }

        func put(fileAt _: URL, to _: URL, headers _: [String: String]) async throws(MsgrAPIError) {
            throw .transport(URLError(.unsupportedURL))
        }
    }

    private nonisolated static let relayKey = Data(repeating: 0x11, count: 32)
    private nonisolated static let relayNonce = Data(repeating: 0x22, count: 12)

    private func attachmentServer() -> RouteStubURLProtocol.Server {
        let server = RouteStubURLProtocol.makeServer(
            credential: DeviceCredential(aci: BackupPaidFixture.localAci, deviceId: 1, password: "relay-device")
        )
        server.on(
            "GET /v1/attachments/\(BackupPaidFixture.ids[0])/download-url",
            .json(200, #"{"downloadUrl":"https://objects.test/download"}"#)
        )
        return server
    }

    /// Leaves the first attachment relay-only, so the source must download and verify it.
    private func relayOnlyRow(_ fixture: BackupPaidFixture, digest: Data) async throws -> BackupMediaRow {
        try await fixture.database.queue.write { db in
            try db.execute(sql: """
            UPDATE attachments SET local_file = NULL, file_key = NULL, file_nonce = NULL,
                transport_key = ?, transport_nonce = ?, digest = ? WHERE remote_id = ?
            """, arguments: [Self.relayKey, Self.relayNonce, digest, BackupPaidFixture.ids[0]])
        }
        return try XCTUnwrap(BackupMediaStore(database: fixture.database).eligible().first)
    }

    func testDownloadTransportDigestAndAuthenticationFailuresAreDistinct() async throws {
        let fixture = try BackupPaidFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let id = BackupPaidFixture.ids[0]
        let nonce = Self.relayNonce
        let ciphertext = try AttachmentCipher.seal(
            BackupPaidFixture.plaintexts[0], key: Self.relayKey, nonce: nonce
        )
        let attachmentServer = attachmentServer()
        let expected: [BackupPaidMediaFailure] = [.downloadFailed, .digestMismatch, .authenticationFailed]
        for (index, failure) in expected.enumerated() {
            var downloaded = ciphertext
            if index == 2 {
                downloaded[downloaded.count - 1] ^= 1
            }
            let digest = index == 1 ? Data(count: 32) : Data(SHA256.hash(data: downloaded))
            let row = try await relayOnlyRow(fixture, digest: digest)
            let download = fixture.root.appendingPathComponent("download-\(index)")
            let output = fixture.root.appendingPathComponent("sealed-\(index)")
            let source = BackupPaidMediaSource(
                attachments: fixture.attachments, attachmentClient: attachmentServer.client,
                transport: Download(file: download, bytes: downloaded, fails: index == 0)
            )
            do {
                _ = try await source.seal(
                    row, mediaKey: fixture.keys.mediaKey(attachmentId: id), nonce: nonce, to: output
                )
                XCTFail("bad source accepted")
            } catch { XCTAssertEqual(error as? BackupPaidMediaFailure, failure) }
            XCTAssertFalse(FileManager.default.fileExists(atPath: download.path), "download was not cleaned")
            XCTAssertFalse(FileManager.default.fileExists(atPath: output.path), "partial output survived")
            XCTAssertNil(try BackupMediaStore(database: fixture.database).completion(
                backupID: fixture.keys.backupId, attachmentID: id
            ))
        }
        XCTAssertEqual(attachmentServer.requests.count, 3)
        XCTAssertTrue(attachmentServer.requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") != nil })
    }

    func testVerifiedRelayCiphertextResealsToOriginalBytes() async throws {
        let fixture = try BackupPaidFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let id = BackupPaidFixture.ids[0]
        let nonce = Self.relayNonce
        let ciphertext = try AttachmentCipher.seal(
            BackupPaidFixture.plaintexts[0], key: Self.relayKey, nonce: nonce
        )
        let row = try await relayOnlyRow(fixture, digest: Data(SHA256.hash(data: ciphertext)))
        let output = fixture.root.appendingPathComponent("valid-media")
        let source = BackupPaidMediaSource(
            attachments: fixture.attachments, attachmentClient: attachmentServer().client,
            transport: Download(
                file: fixture.root.appendingPathComponent("valid-download"), bytes: ciphertext, fails: false
            )
        )
        let mediaKey = try fixture.keys.mediaKey(attachmentId: id)
        let sealed = try await source.seal(row, mediaKey: mediaKey, nonce: nonce, to: output)
        XCTAssertEqual(try BackupPaidMedia.open(
            Data(contentsOf: output), key: mediaKey, nonce: nonce, digest: sealed.digest
        ), BackupPaidFixture.plaintexts[0])
    }
}
