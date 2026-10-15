import Foundation
@testable import MsgrAppShell
import MsgrConversationFeature
import MsgrProtocol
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
}
