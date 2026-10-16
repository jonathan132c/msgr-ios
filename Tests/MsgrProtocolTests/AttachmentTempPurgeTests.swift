import Foundation
@testable import MsgrProtocol
import XCTest

/// A decrypted temp file left behind when the app dies with a viewer open (no `closeTemp`) is swept by
/// `purgeTemporary`, which the shell runs once at cold launch; the sealed files survive and exporting still works.
final class AttachmentTempPurgeTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testPurgeTemporaryRemovesALeftoverPlaintextAndKeepsTheSealedFiles() throws {
        let root = try XCTUnwrap(directory).appendingPathComponent("attachments", isDirectory: true)
        let store = EncryptedAttachmentStore(root: root)
        let file = try store.storeOutgoing(plaintext: Data("secret".utf8))
        let leftover = try store.exportProtectedTemp(file, fileName: "note.txt")
        XCTAssertTrue(FileManager.default.fileExists(atPath: leftover.path), "the export made no temp file")

        // The process died before the viewer closed: a new launch's store purges what it left.
        let relaunched = EncryptedAttachmentStore(root: root)
        relaunched.purgeTemporary()

        XCTAssertFalse(
            FileManager.default.fileExists(atPath: leftover.path),
            "a decrypted temp file survived the purge"
        )
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: relaunched.temporary.path),
            "the purge left the tmp directory"
        )
        XCTAssertEqual(try relaunched.read(file), Data("secret".utf8), "the purge touched a sealed file")

        let again = try relaunched.exportProtectedTemp(file, fileName: "note.txt")
        XCTAssertEqual(try Data(contentsOf: again), Data("secret".utf8), "exporting after a purge failed")
        relaunched.closeTemp(again)
    }

    func testPurgeTemporaryWithNothingToPurgeIsHarmless() throws {
        let root = try XCTUnwrap(directory).appendingPathComponent("attachments", isDirectory: true)
        let store = EncryptedAttachmentStore(root: root)

        store.purgeTemporary()

        XCTAssertFalse(FileManager.default.fileExists(atPath: store.temporary.path))
    }
}
