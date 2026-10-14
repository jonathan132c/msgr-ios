import Foundation
import MsgrProtocol
import MsgrSecurity
import MsgrStorage
import XCTest

/// AC4 (MSGR-5.5-IOS), app-hosted on iOS so the data-protection file attributes are real: a received attachment on disk
/// does NOT open under the key the sender put in the envelope (it is re-sealed under a per-file key that lives only in
/// the SQLCipher `attachments` row), it and its directory are excluded from backup, and both carry
/// `NSFileProtectionComplete`.
///
/// The test wraps the store's real protection step to record what it applied to each path, and reads the file's
/// protection attribute back on every run. The simulator neither locks files nor reports a protection class (see
/// `assertComplete`), so only a device run proves the attribute itself: AC4's protection-class leg is device-only
/// evidence, and a simulator pass proves only the wrap, the backup exclusion and the class the store applied. The
/// locked-device check is step 8 of docs/manual-tests.md.
final class AttachmentFileProtectionTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AttachmentFileProtectionTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testAReceivedFileIsWrappedExcludedFromBackupAndComplete() throws {
        let root = try XCTUnwrap(directory)
        let database = try MsgrDatabase.open(
            at: root.appendingPathComponent(MsgrDatabase.fileName),
            keychain: InMemoryKeychain()
        )
        let messages = MessageStore(database: database)
        let applied = AppliedProtection()
        let store = EncryptedAttachmentStore(
            root: root.appendingPathComponent("attachments", isDirectory: true),
            applyProtection: { protection, path in
                try EncryptedAttachmentStore.systemProtection(protection, path)
                applied.record(protection, path)
            }
        )

        let plaintext = Data((0 ..< 300_000).map { UInt8(truncatingIfNeeded: $0 &* 7) })
        let transportKey = AttachmentCipher.generateKey()
        let transportNonce = AttachmentCipher.generateNonce()
        let messageID = try receive(
            plaintext,
            key: transportKey,
            nonce: transportNonce,
            into: messages,
            store: store
        )

        let stored = try messages.attachment(messageID: messageID, position: 0)
        let local = try XCTUnwrap(stored.localFile, "the per-file key lives in the attachments row")
        XCTAssertNil(stored.transportKey)
        let url = try XCTUnwrap(store.url(for: local.fileID))
        let onDisk = try Data(contentsOf: url)

        // Wrapped: the plaintext (envelope) key alone does not open it; the row's per-file key does.
        XCTAssertThrowsError(try AttachmentCipher.open(onDisk, key: transportKey, nonce: transportNonce))
        XCTAssertEqual(try AttachmentCipher.open(onDisk, key: local.key, nonce: local.nonce), plaintext)

        // Excluded from iCloud / iTunes backup, the file and its directory.
        XCTAssertEqual(try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        XCTAssertEqual(try store.root.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)

        // NSFileProtectionComplete, the file and its directory.
        try assertComplete(url, applied)
        try assertComplete(store.root, applied)

        // A decrypted temp file is protected too, and gone once closed.
        let temp = try store.exportProtectedTemp(local, fileName: "a.pdf")
        try assertComplete(temp, applied)
        store.closeTemp(temp)
        XCTAssertFalse(FileManager.default.fileExists(atPath: temp.path))
    }

    /// The store applied `.complete` to `url` through the real `FileManager.setAttributes`, and the file system's own
    /// protection attribute is read back on every run. A device must report `NSFileProtectionComplete`. The iOS
    /// simulator reports no `.protectionKey` at all, not even for a file written with `.completeFileProtection`
    /// (measured on the iOS 17.5 runtime), so only there is an absent attribute tolerated. A simulator that starts
    /// reporting one must report `.complete` too. A wrong class fails everywhere.
    private func assertComplete(
        _ url: URL,
        _ applied: AppliedProtection,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        XCTAssertEqual(applied.protection(of: url.path), .complete, url.lastPathComponent, file: file, line: line)
        let reported = try FileManager.default.attributesOfItem(atPath: url.path)[.protectionKey]
        if let reported {
            XCTAssertEqual(
                reported as? FileProtectionType,
                .complete,
                "\(url.lastPathComponent) protection attribute",
                file: file,
                line: line
            )
        } else {
            #if !targetEnvironment(simulator)
                XCTFail("\(url.lastPathComponent) has no protection attribute on a device", file: file, line: line)
            #endif
        }
    }

    /// The sender seals `plaintext` under the transport key (which travels only inside the Signal envelope); the
    /// receiver applies it pending, ingests the download and marks it stored. Returns the message id.
    private func receive(
        _ plaintext: Data,
        key transportKey: Data,
        nonce transportNonce: Data,
        into messages: MessageStore,
        store: EncryptedAttachmentStore
    ) throws -> String {
        let download = try XCTUnwrap(directory).appendingPathComponent("download")
        let sealed = try AttachmentCipher.seal(plaintext, to: download, key: transportKey, nonce: transportNonce)
        let outcome = try messages.apply(
            .attachment(
                timestamp: 1,
                body: nil,
                attachments: [
                    NewAttachment(
                        remoteID: UUID().uuidString,
                        contentType: "application/pdf",
                        fileName: "a.pdf",
                        size: Int64(plaintext.count),
                        digest: sealed.digest,
                        transportKey: transportKey,
                        transportNonce: transportNonce,
                        state: .pending
                    ),
                ]
            ),
            guid: UUID().uuidString,
            sourceAci: UUID().uuidString,
            sourceDeviceId: 1,
            receivedAt: 1
        )
        guard case let .storedAttachment(messageID, _) = outcome else {
            XCTFail("expected .storedAttachment, got \(outcome)")
            throw UnexpectedOutcome()
        }
        let file = try store.ingest(
            transportCiphertextAt: download,
            transportKey: transportKey,
            transportNonce: transportNonce,
            digest: sealed.digest
        )
        XCTAssertTrue(try messages.markStored(messageID: messageID, position: 0, file: file))
        return messageID
    }
}

/// The last protection class the store applied to each path.
private final class AppliedProtection: @unchecked Sendable {
    private let lock = NSLock()
    private var byPath: [String: FileProtectionType] = [:]

    func record(_ protection: FileProtectionType, _ path: String) {
        lock.lock()
        defer { lock.unlock() }
        byPath[URL(fileURLWithPath: path).standardizedFileURL.path] = protection
    }

    func protection(of path: String) -> FileProtectionType? {
        lock.lock()
        defer { lock.unlock() }
        return byPath[URL(fileURLWithPath: path).standardizedFileURL.path]
    }
}

/// A guard that must fail the test (never skip it) when `apply` does not store the attachment.
private struct UnexpectedOutcome: Error {}
