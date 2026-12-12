import Foundation
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-32.13-IOS AC3: every imported record lands ONLY in the encrypted store — the raw database bytes hold no name,
/// username, key or hash; no staging or temp file is written; the relay never sees them; and the captured process
/// logs (stdout, stderr, the unified log — proven able to see by their canary) carry none either, across the success,
/// the tampered-ciphertext and the malformed-response paths.
final class LinkedStateImportPrivacyTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// The plaintext facts of the snapshot, as bytes in every form a leak could take.
    private static var markers: [Data] {
        LinkedStateFixture.secrets + [
            Data("Tuesdays".utf8), Data("cara.07".utf8), LinkedStateFixture.aliceHashes[1].data(using: .utf8) ?? Data(),
        ]
    }

    private func contains(_ haystack: Data, anyOf markers: [Data]) -> Bool {
        markers.contains { !$0.isEmpty && haystack.range(of: $0) != nil }
    }

    /// Every regular file under `url`, recursively.
    private func files(under url: URL) -> [URL] {
        let keys: [URLResourceKey] = [.isRegularFileKey]
        let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys)
        return (enumerator?.allObjects as? [URL] ?? []).filter {
            (try? $0.resourceValues(forKeys: Set(keys)).isRegularFile) == true
        }
    }

    /// The file's bytes, or nil only when it no longer exists; any other read failure still throws.
    private func contentsIfPresent(_ file: URL) throws -> Data? {
        do {
            return try Data(contentsOf: file)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
    }

    private func temporaryEntries() -> Set<String> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: NSTemporaryDirectory())) ?? []
        return Set(names)
    }

    /// Seeds the phone with a contact only THIS run knows. The temporary directory is shared with every other process
    /// of the user (other test runs seeding the same fixture, the system's `Deleting-…` renames), so only a value no
    /// other process can hold attributes a staged file there to this import.
    private func seedRunContact(_ account: LinkedStateAccount) throws -> (aci: String, username: Username) {
        let aci = UUID().uuidString.lowercased()
        let nickname = "r" + UUID().uuidString.lowercased().filter(\.isHexDigit).prefix(24)
        let username = try XCTUnwrap(Username("\(nickname).42"))
        try PeerProfileStore(database: account.phone.database).rememberUsername(aci: aci, username: username)
        return (aci, username)
    }

    /// The success path (request, the phone's answer, the iPad's processor, the importer, the store), the tampered
    /// ciphertext path and the malformed-response path.
    private func driveEveryPath(_ account: LinkedStateAccount, importer: LinkedStateImporter) async throws {
        try await account.linked.sender.sendSnapshotRequest(timestamp: 1_800_000_900_000)
        let request = try XCTUnwrap(account.linked.batches(to: account.phone.aci).last)
        _ = try await account.process(MessagingFixture.envelope(request, from: account.linked, toDevice: 1))
        let batches = try account.chunkBatches()
        // The tampered path first (a flipped ciphertext byte on a copy), then the genuine chunks.
        let genuine = try MessagingFixture.envelope(XCTUnwrap(batches.first), from: account.phone, toDevice: 2)
        var bytes = genuine.content
        bytes[bytes.count - 1] ^= 0xFF
        let tampered = IncomingEnvelope(
            guid: genuine.guid, type: genuine.type, sourceAci: genuine.sourceAci,
            sourceDeviceId: genuine.sourceDeviceId, timestamp: genuine.timestamp, content: bytes
        )
        _ = try await account.linked.processor.process(tampered)
        for batch in batches {
            _ = try await account.linked.processor.process(
                MessagingFixture.envelope(batch, from: account.phone, toDevice: 2)
            )
        }
        // The malformed path: a complete response that does not decode.
        let garbage = try XCTUnwrap(ContentDocument.SnapshotChunk(
            timestamp: 9_000_000_000_000, snapshotId: LinkedStateImporterOrderTests.responseC, index: 0, total: 1,
            data: Data(#"{"v":1,"contacts":[{"aci":"Alice Liddell","extra":"cara.07"}]}"#.utf8)
        ))
        await importer.receive(IncomingSnapshotChunk(chunk: garbage))
    }

    func testNothingSensitiveLeavesTheEncryptedStoreOnAnyPath() async throws {
        let root = try XCTUnwrap(directory)
        let account = try await LinkedStateAccount.makeAskingForState(in: root)
        let (runAci, runUsername) = try seedRunContact(account)
        let progress = InitialStateProgressFeed()
        let store = LinkedStateImportStore(database: account.linked.database)
        let importer = LinkedStateImporter(store: store, progress: progress)
        await account.linked.processor.setSnapshotChunkHandler(importer)
        let defaultsBefore = Set(UserDefaults.standard.dictionaryRepresentation().keys)
        let temporaryBefore = temporaryEntries()

        let capture = try ProcessLogCapture()

        try await driveEveryPath(account, importer: importer)

        let captured = try await capture.finish()

        XCTAssertTrue(try store.isInitialSyncComplete(), "the success path never ran")
        XCTAssertEqual(progress.latest, .rejected, "the malformed path never ran")
        // The run's own contact travelled through the import, so its absence from the temporary directory means
        // something.
        XCTAssertEqual(
            try PeerProfileStore(database: account.linked.database).profile(aci: runAci)?.username,
            runUsername.value, "the run's own contact was never imported"
        )
        let runMarkers = [Data(runUsername.value.utf8), Data(runAci.utf8)]
        // Logs: nothing from any channel.
        let logged = Data(captured.all.utf8)
        XCTAssertFalse(
            contains(logged, anyOf: Self.markers + runMarkers), "a name, key or username reached the captured logs"
        )

        // Disk: the raw database (and any journal) holds none of it; the test's files are only database files.
        let padFiles = files(under: root.appendingPathComponent("linked-2"))
        XCTAssertFalse(padFiles.isEmpty)
        for file in padFiles {
            XCTAssertTrue(
                file.lastPathComponent.hasPrefix(MsgrDatabase.fileName), "an extra file: \(file.lastPathComponent)"
            )
        }
        for file in files(under: root) {
            let content = try Data(contentsOf: file)
            XCTAssertFalse(
                contains(content, anyOf: Self.markers + runMarkers), "plaintext in \(file.lastPathComponent)"
            )
        }
        // No staging: nothing new in the temporary directory carries this run's imported data (the log capture's
        // own files excepted). The directory is shared with other processes, which write the fixed fixture's values
        // too and rename their own leftovers to `Deleting-…`, so it is scanned for the run's own markers only.
        let added = temporaryEntries().subtracting(temporaryBefore).filter { !$0.hasPrefix("LogCapture-") }
        for name in added {
            let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(name)
            for file in files(under: url) {
                // A file another process removed between listing and reading holds nothing.
                guard let content = try contentsIfPresent(file) else { continue }
                XCTAssertFalse(contains(content, anyOf: runMarkers), "plaintext staged at \(name)")
            }
        }
        let defaultsAfter = Set(UserDefaults.standard.dictionaryRepresentation().keys)
        XCTAssertEqual(defaultsAfter, defaultsBefore, "a default was written")

        // The wire: neither the iPad's nor the phone's requests carry the data, and the request is never plaintext.
        for traffic in account.relayTraffic {
            XCTAssertFalse(contains(traffic, anyOf: Self.markers), "plaintext on the relay")
            XCTAssertNil(traffic.range(of: Data("snapshotRequest".utf8)), "the request travelled in the clear")
        }
    }

    func testTheEncryptedStoreCannotBeReadWithAnotherKey() async throws {
        let root = try XCTUnwrap(directory)
        let account = try await LinkedStateAccount.makeAskingForState(in: root)
        let store = LinkedStateImportStore(database: account.linked.database)
        let importer = LinkedStateImporter(store: store, progress: InitialStateProgressFeed())
        for chunk in try LinkedStateImporterOrderTests.cut(
            LinkedInitialStateDecoderTests.vectorSnapshot(), parts: 1, id: LinkedStateImporterOrderTests.responseA,
            timestamp: 1
        ) {
            await importer.receive(IncomingSnapshotChunk(chunk: chunk))
        }
        XCTAssertTrue(try store.isInitialSyncComplete())

        let wrongKey = InMemoryKeychain(seed: [KeychainItem.dbKey.rawValue: Data(repeating: 0x01, count: 32)])
        XCTAssertThrowsError(
            try MsgrDatabase.open(at: account.linked.party.databaseURL, keychain: wrongKey),
            "the imported database opened with another key"
        )
    }
}
