import Foundation
@testable import MsgrAppShell
import MsgrCameraFeature
import MsgrProtocol
import XCTest

/// MSGR-31.2-IOS (AC5): a capture a killed app left in the camera's temporary directory is deleted by the cold-launch
/// purge — the same `purgeLeftoverPlaintext` the attachment store runs before any screen exists.
final class CameraSweepTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CameraSweepTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testTheLaunchSweepDeletesALeftoverCapture() throws {
        let root = try XCTUnwrap(directory)
        let systemTemporary = root.appendingPathComponent("tmp", isDirectory: true)
        // What a killed app leaves: a capture written by the camera's own store, never discarded.
        let leftover = try CameraCaptureStore(base: systemTemporary).write(Data("captured".utf8))
        XCTAssertTrue(FileManager.default.fileExists(atPath: leftover.fileURL.path))
        let store = EncryptedAttachmentStore(root: root.appendingPathComponent("attachments", isDirectory: true))

        AppEnvironment.purgeLeftoverPlaintext(store: store, systemTemporary: systemTemporary)

        XCTAssertFalse(FileManager.default.fileExists(atPath: leftover.fileURL.path), "a leftover capture survived")
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: CameraCaptureStore.directory(in: systemTemporary).path),
            "the camera's directory survived the launch sweep"
        )
    }
}
