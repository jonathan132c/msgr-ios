import Foundation
import LibSignalClient
@testable import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
import MsgrSecurity
import MsgrStorage
import XCTest

/// One PUT a recording transport saw: the body read from the file at PUT time.
struct RecordedPut {
    let body: Data
    let url: URL
    let headers: [String: String]
}

/// MSGR-9.4-IOS AC2 + AC5 through the production coordinator over a real seeded encrypted database, the Keychain seam
/// holding the vector's derived keys, a route-stubbed server and a recording object transport.
///
/// - AC2: one signed `POST /v1/backups/upload-url` (the signature re-verifies with libsignal over the exact path and
///   body; no Authorization header), then exactly ONE PUT whose body is the nonce-prefixed archive that decrypts under
///   the archive key — and nothing else (zero media). An object at the 100 MiB cap uploads; one byte over is refused
///   with zero requests.
/// - AC5: a paid tier intent refuses before any request, builds no archive and records nothing.
/// - Success is recorded only after the PUT; a failed request or upload records nothing; the run directory is empty
///   afterwards either way.
final class BackupRunnerTests: XCTestCase {
    private static let route = "POST /v1/backups/upload-url"
    private static let now: Int64 = 1_760_000_000_000
    private static let runNonce = Data(repeating: 0x5A, count: 12)
    private static let uploadResponse = #"{"uploadUrl":"https://objects.test/backups/archive?sig=1","#
        + #""uploadHeaders":{"content-length":"1"}}"#

    /// Records every PUT (the body read from the file at PUT time) and optionally fails it.
    final class RecordingTransport: AttachmentObjectTransport, @unchecked Sendable {
        private let lock = NSLock()
        private var recorded: [RecordedPut] = []
        private let fails: Bool

        init(fails: Bool = false) {
            self.fails = fails
        }

        var puts: [RecordedPut] {
            lock.withLock { recorded }
        }

        func put(fileAt file: URL, to url: URL, headers: [String: String]) async throws(MsgrAPIError) {
            let body = (try? Data(contentsOf: file)) ?? Data()
            lock.withLock { recorded.append(RecordedPut(body: body, url: url, headers: headers)) }
            if fails {
                throw .transport(URLError(.networkConnectionLost))
            }
        }

        func get(from _: URL) async throws(MsgrAPIError) -> URL {
            throw .transport(URLError(.unsupportedURL))
        }
    }

    private struct Harness {
        let server: RouteStubURLProtocol.Server
        let keychain: InMemoryKeychain
        let database: MsgrDatabase
        let transport: RecordingTransport
        let work: URL
        let keys: BackupKeys

        var preferences: PreferencesStore {
            PreferencesStore(database: database)
        }

        func runner(measuredSize: @escaping @Sendable (Int64) -> Int64 = { $0 }) -> BackupRunner {
            BackupRunner(
                database: database,
                keychain: keychain,
                client: server.client,
                transport: transport,
                localAci: BackupArchiveSeed.localAci,
                workDirectory: work,
                now: { BackupRunnerTests.now },
                makeNonce: { BackupRunnerTests.runNonce },
                measuredSize: measuredSize
            )
        }

        /// What is left under the work directory.
        func leftovers() throws -> [String] {
            guard FileManager.default.fileExists(atPath: work.path) else { return [] }
            return try FileManager.default.contentsOfDirectory(atPath: work.path)
        }
    }

    private var directory: URL?

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func makeHarness(
        tier: BackupTier = .free,
        storeKeys: Bool = true,
        transportFails: Bool = false
    ) throws -> Harness {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("BackupRunner-\(UUID().uuidString)", isDirectory: true)
        directory = root
        let keychain = InMemoryKeychain()
        let database = try BackupArchiveSeed.database(in: root.appendingPathComponent("db"), keychain: keychain)
        let keys = try BackupKeys(recoveryKey: BackupKeysVectorTests.vectorKey())
        if storeKeys {
            try keychain.set(keys.backupId, for: .backupId)
            try keychain.set(keys.authKeyBytes, for: .backupAuthKey)
            try keychain.set(keys.archiveKey, for: .backupArchiveKey)
        }
        try PreferencesStore(database: database).writeBackupSetup(
            StoredBackupSetup(state: .pendingFirstBackup, tierIntent: tier, activeTier: tier == .free ? .free : nil)
        )
        return Harness(
            server: RouteStubURLProtocol.makeServer(),
            keychain: keychain,
            database: database,
            transport: RecordingTransport(fails: transportFails),
            work: root.appendingPathComponent("work", isDirectory: true),
            keys: keys
        )
    }

    private func scriptUpload(_ harness: Harness) {
        harness.server.on(Self.route, .json(200, Self.uploadResponse))
    }

    func testAFreeBackupSendsOneSignedRequestAndOnePutOfTheNoncePrefixedArchive() async throws {
        let harness = try makeHarness()
        scriptUpload(harness)

        let recorded = try await harness.runner().run()

        XCTAssertEqual(recorded, Self.now)
        let requests = harness.server.requests
        XCTAssertEqual(requests.map(RouteStubURLProtocol.route(of:)), [Self.route], "one request, no media route")
        let request = try XCTUnwrap(requests.first)
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"), "never the device credential")
        let body = try XCTUnwrap(request.httpBody)
        XCTAssertEqual(request.value(forHTTPHeaderField: BackupHeader.timestamp), String(Self.now))
        XCTAssertEqual(
            request.value(forHTTPHeaderField: BackupHeader.id),
            harness.keys.backupId.base64EncodedString()
        )
        let signature = try XCTUnwrap(request.value(forHTTPHeaderField: BackupHeader.signature).flatMap {
            Data(base64Encoded: $0)
        })
        let message = BackupRequestSigner.canonicalString(
            method: "POST",
            pathAndQuery: "/v1/backups/upload-url",
            timestamp: Self.now,
            body: body
        )
        XCTAssertTrue(
            try PublicKey(harness.keys.authPublicKey).verifySignature(message: message, signature: signature),
            "the upload-url request's signature does not verify over its own path and body"
        )

        let puts = harness.transport.puts
        XCTAssertEqual(puts.count, 1, "the free tier uploads the archive once and nothing else")
        let put = try XCTUnwrap(puts.first)
        XCTAssertEqual(put.url.absoluteString, "https://objects.test/backups/archive?sig=1")
        XCTAssertEqual(put.headers, ["content-length": "1"])
        let contentLength = try XCTUnwrap(
            JSONSerialization.jsonObject(with: body) as? [String: Int]
        )["contentLength"]
        XCTAssertEqual(contentLength, put.body.count, "the signed length is the uploaded object's")
        XCTAssertEqual(put.body.prefix(12), Self.runNonce, "the base nonce is the object's first 12 bytes")
        let lines = try BackupArchive.lines(ofObject: put.body, key: harness.keys.archiveKey)
        XCTAssertEqual(lines.compactMap(BackupArchiveRecord.init(line:)).count, lines.count)
        XCTAssertEqual(lines.filter { $0.hasPrefix(#"{"t":"message""#) }.count, BackupArchiveSeed.archivedMessages)

        XCTAssertEqual(try harness.preferences.readBackupLastSuccess(), Self.now)
        XCTAssertEqual(
            try harness.preferences.readBackupSetup(),
            StoredBackupSetup(state: .on, tierIntent: .free, activeTier: .free)
        )
        XCTAssertEqual(try harness.leftovers(), [], "the protected temp files were not cleaned")
    }

    func testAnObjectAtTheCapUploadsAndOneByteOverIsRefusedBeforeAnyRequest() async throws {
        let atCap = try makeHarness()
        scriptUpload(atCap)
        try await atCap.runner(measuredSize: { _ in BackupRunner.freeTierLimit }).run()
        XCTAssertEqual(atCap.server.requests.count, 1)
        XCTAssertEqual(atCap.transport.puts.count, 1)

        let over = try makeHarness()
        scriptUpload(over)
        do {
            try await over.runner(measuredSize: { _ in BackupRunner.freeTierLimit + 1 }).run()
            XCTFail("an archive above 100 MiB must be refused")
        } catch {
            XCTAssertEqual(error, .tooLarge)
        }
        XCTAssertEqual(over.server.requests.count, 0, "the refusal must come before the upload-url request")
        XCTAssertEqual(over.transport.puts.count, 0)
        XCTAssertNil(try over.preferences.readBackupLastSuccess())
        XCTAssertEqual(try over.preferences.readBackupSetup().state, .pendingFirstBackup)
        XCTAssertEqual(try over.leftovers(), [])
    }

    func testAPaidIntentWithoutAPaidProviderSendsNothingAndRecordsNothing() async throws {
        let harness = try makeHarness(tier: .paid)
        scriptUpload(harness)

        do {
            try await harness.runner().run()
            XCTFail("a paid intent must not run a free backup")
        } catch {
            XCTAssertEqual(error, .paidTierNotActive)
        }

        XCTAssertEqual(harness.server.requests.count, 0, "no free archive was sent as a substitute")
        XCTAssertEqual(harness.transport.puts.count, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: harness.work.path), "no archive was even built")
        XCTAssertNil(try harness.preferences.readBackupLastSuccess())
        XCTAssertEqual(
            try harness.preferences.readBackupSetup(),
            StoredBackupSetup(state: .pendingFirstBackup, tierIntent: .paid)
        )
    }

    func testAFailedRequestOrUploadRecordsNothingAndCleansUp() async throws {
        let refused = try makeHarness()
        try refused.preferences.recordBackupSuccess(at: 1000)
        refused.server.on(Self.route, .json(500, "{}"))
        do {
            try await refused.runner().run()
            XCTFail("a 500 must fail the run")
        } catch {
            XCTAssertEqual(error, .uploadFailed)
        }
        XCTAssertEqual(refused.transport.puts.count, 0)
        XCTAssertEqual(try refused.preferences.readBackupLastSuccess(), 1000, "last success must not move")
        XCTAssertEqual(try refused.leftovers(), [])

        let dropped = try makeHarness(transportFails: true)
        try dropped.preferences.recordBackupSuccess(at: 2000)
        scriptUpload(dropped)
        do {
            try await dropped.runner().run()
            XCTFail("a failed PUT must fail the run")
        } catch {
            XCTAssertEqual(error, .uploadFailed)
        }
        XCTAssertEqual(dropped.transport.puts.count, 1)
        XCTAssertEqual(try dropped.preferences.readBackupLastSuccess(), 2000, "success recorded before the upload")
        XCTAssertEqual(try dropped.leftovers(), [])
    }

    func testTheServersTierCapAndMissingKeysAreDistinctFailures() async throws {
        let capped = try makeHarness()
        capped.server.on(Self.route, .json(413, #"{"error":{"code":"PAYLOAD_TOO_LARGE"}}"#))
        do {
            try await capped.runner().run()
            XCTFail("413 must fail")
        } catch {
            XCTAssertEqual(error, .tooLarge)
        }

        let keyless = try makeHarness(storeKeys: false)
        scriptUpload(keyless)
        do {
            try await keyless.runner().run()
            XCTFail("no keys must fail")
        } catch {
            XCTAssertEqual(error, .keysUnavailable)
        }
        XCTAssertEqual(keyless.server.requests.count, 0)
    }

    func testARunSweepsTheDirectoryAKilledEarlierRunLeftBehind() async throws {
        let harness = try makeHarness()
        scriptUpload(harness)
        let abandoned = harness.work.appendingPathComponent("backup-abandoned", isDirectory: true)
        try FileManager.default.createDirectory(at: abandoned, withIntermediateDirectories: true)
        try Data([0x01]).write(to: abandoned.appendingPathComponent("archive"))
        let abandonedRestore = harness.work.appendingPathComponent("restore-abandoned", isDirectory: true)
        try FileManager.default.createDirectory(at: abandonedRestore, withIntermediateDirectories: true)
        try Data([0x03]).write(to: abandonedRestore.appendingPathComponent("records"))
        let unrelated = harness.work.appendingPathComponent("keep-me")
        try Data([0x02]).write(to: unrelated)

        try await harness.runner().run()

        XCTAssertEqual(try harness.leftovers(), ["keep-me"], "an abandoned run directory must be swept, nothing else")
    }
}
