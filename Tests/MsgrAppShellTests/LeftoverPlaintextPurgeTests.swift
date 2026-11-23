import Foundation
@testable import MsgrAppShell
import MsgrConversationFeature
import MsgrProtocol
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-5.5-IOS: the cold-launch purge deletes every plaintext copy a dead process left — the store's decrypted temp
/// files and the conversation screen's `msgr-outgoing` / `msgr-voice` scratch copies — and nothing sealed.
final class LeftoverPlaintextPurgeTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("LeftoverPlaintextPurgeTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testTheLaunchPurgeDeletesLeftoverPlaintextAndKeepsSealedFiles() throws {
        let root = try XCTUnwrap(directory)
        let systemTemporary = root.appendingPathComponent("tmp", isDirectory: true)
        let store = EncryptedAttachmentStore(root: root.appendingPathComponent("attachments", isDirectory: true))
        let sealed = try store.storeOutgoing(plaintext: Data("photo".utf8))
        let viewed = try store.exportProtectedTemp(sealed, fileName: "photo.jpg")
        let scratch = try [AttachmentScratch.outgoingName, AttachmentScratch.voiceName].map { name in
            let directory = AttachmentScratch.directory(name, in: systemTemporary)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let copy = directory.appendingPathComponent(UUID().uuidString.lowercased())
            try Data("plaintext".utf8).write(to: copy)
            return copy
        }

        AppEnvironment.purgeLeftoverPlaintext(store: store, systemTemporary: systemTemporary)

        XCTAssertFalse(FileManager.default.fileExists(atPath: viewed.path), "a decrypted temp file survived")
        for copy in scratch {
            XCTAssertFalse(
                FileManager.default.fileExists(atPath: copy.path),
                "a\(copy.deletingLastPathComponent().lastPathComponent) copy survived"
            )
        }
        XCTAssertEqual(try store.read(sealed), Data("photo".utf8), "the purge touched a sealed file")
    }

    /// MSGR-9.6-IOS: a restore killed mid-stage leaves `msgr-backups/restore-*` — decrypted archive lines — behind, and
    /// the next launch is a registered one that never offers the restore step again. The cold-launch purge sweeps it
    /// (and an abandoned `backup-*`), and nothing else in the work directory.
    func testTheLaunchPurgeSweepsAbandonedBackupRunDirectories() throws {
        let root = try XCTUnwrap(directory)
        let systemTemporary = root.appendingPathComponent("tmp", isDirectory: true)
        let work = systemTemporary.appendingPathComponent("msgr-backups", isDirectory: true)
        for name in ["restore-stale", "backup-stale"] {
            let stale = work.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: stale, withIntermediateDirectories: true)
            try Data("{\"t\":\"message\"}\n".utf8).write(to: stale.appendingPathComponent("records"))
        }
        try Data([0x02]).write(to: work.appendingPathComponent("keep-me"))
        let store = EncryptedAttachmentStore(root: root.appendingPathComponent("attachments", isDirectory: true))

        AppEnvironment.purgeLeftoverPlaintext(store: store, systemTemporary: systemTemporary)

        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: work.path).sorted(), ["keep-me"],
            "an abandoned restore / backup run directory survived the launch purge"
        )
    }

    /// MSGR-11.86-IOS: the cold-launch purge runs when the attachment store is built, BEFORE the launch open moves an
    /// older install's Application Support `attachments/` into the container. A decrypted temp file a dead older
    /// process left there is carried along by that move — the production open must purge it after the move, in the
    /// same launch, while every sealed file it moved stays readable.
    func testLegacyTemporaryPlaintextIsPurgedAfterMigration() throws {
        let base = try XCTUnwrap(directory)
        let now = Date()
        let legacy = base.appendingPathComponent("ApplicationSupport", isDirectory: true)
        let container = base.appendingPathComponent("container", isDirectory: true)
        let legacyStore = EncryptedAttachmentStore(root: SharedContainer.attachmentsURL(in: legacy))
        let sealed = try legacyStore.storeOutgoing(plaintext: Data("photo".utf8))
        let leftover = try legacyStore.exportProtectedTemp(sealed, fileName: "photo.jpg")
        let relative = String(leftover.path.dropFirst(legacy.path.count))
        let migratedLeftover = URL(fileURLWithPath: container.path + relative)
        let store = EncryptedAttachmentStore(root: SharedContainer.attachmentsURL(in: container))
        let existingSealed = try store.storeOutgoing(plaintext: Data("container photo".utf8))
        // `makeAttachmentStore`'s cold-launch purge: it runs first, while the plaintext is still in the legacy tree.
        AppEnvironment.purgeLeftoverPlaintext(
            store: store,
            systemTemporary: base.appendingPathComponent("system-tmp", isDirectory: true)
        )
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: leftover.path),
            "the early purge must leave the legacy plaintext for migration to carry"
        )

        let database = try AppEnvironment.openSharedStore(
            root: container,
            legacyRoot: legacy,
            keychain: InMemoryKeychain(),
            attachmentStore: store,
            now: { now }
        )
        defer { try? database.close() }

        XCTAssertFalse(FileManager.default.fileExists(atPath: leftover.path), "the move did not carry the legacy tree")
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: migratedLeftover.path),
            "a decrypted temp file the migration moved into the container survived the launch open"
        )
        XCTAssertEqual(try store.read(sealed), Data("photo".utf8), "the post-migration purge touched a sealed file")
        XCTAssertEqual(
            try store.read(existingSealed), Data("container photo".utf8),
            "merging the legacy attachments must preserve the container's sealed files"
        )
    }
}
