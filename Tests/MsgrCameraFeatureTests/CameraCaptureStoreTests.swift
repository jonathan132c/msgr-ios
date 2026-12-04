import Foundation
@testable import MsgrCameraFeature
import XCTest

/// MSGR-31.2-IOS (AC5): a capture lives only in the camera's protected temporary directory — discarding it (Back) and
/// closing the sheet each leave that directory empty and the photo library's count unchanged.
@MainActor
final class CameraCaptureStoreTests: XCTestCase {
    private var base: URL?

    override func setUp() async throws {
        base = try makeTemporaryBase()
    }

    override func tearDown() async throws {
        if let base {
            try? FileManager.default.removeItem(at: base)
        }
    }

    /// A camera holding one capture under review, and the library count read before the shutter.
    private struct Opened {
        let model: CameraModel
        let store: CameraCaptureStore
        let libraryCountBefore: Int
    }

    private func openedCamera(library: CountingPhotoLibrary) async throws -> Opened {
        let store = try CameraCaptureStore(base: XCTUnwrap(base))
        let model = CameraModel(
            capture: RecordingCapture(), authorization: StubAuthorization(.authorized), settings: nil, store: store
        )
        await model.open()
        let before = library.count
        await model.shutterTapped()
        XCTAssertNotNil(model.review)
        XCTAssertEqual(captureFiles(in: store).count, 1, "the capture was not written to the temporary directory")
        return Opened(model: model, store: store, libraryCountBefore: before)
    }

    func testDiscardDeletesTheCaptureAndLeavesTheLibraryUntouched() async throws {
        let library = CountingPhotoLibrary()
        let opened = try await openedCamera(library: library)
        let model = opened.model
        let store = opened.store
        let before = opened.libraryCountBefore

        model.backFromReview()

        XCTAssertNil(model.review, "Back did not return to the camera")
        let discard = try XCTUnwrap(model.discardTask, "Back started no delete")
        await discard.value
        XCTAssertEqual(captureFiles(in: store), [], "a discarded capture stayed in the temporary directory")
        XCTAssertEqual(library.count, before, "the photo library changed")
    }

    func testClosingTheSheetDeletesTheCaptureAndLeavesTheLibraryUntouched() async throws {
        let library = CountingPhotoLibrary()
        let opened = try await openedCamera(library: library)
        let model = opened.model
        let store = opened.store
        let before = opened.libraryCountBefore

        await model.close()

        XCTAssertNil(model.review)
        XCTAssertEqual(captureFiles(in: store), [], "closing the sheet left the capture behind")
        XCTAssertEqual(library.count, before, "the photo library changed")
    }

    /// Every capture file and the directory are given complete protection and kept out of backups.
    func testCapturesAreWrittenWithCompleteProtection() throws {
        let protected = ProtectionLog()
        let store = try CameraCaptureStore(base: XCTUnwrap(base), applyProtection: protected.record)

        let capture = try store.write(Data([1, 2, 3]))

        XCTAssertEqual(protected.entries.map(\.0), [.complete, .complete])
        XCTAssertEqual(
            protected.entries.map(\.1.standardizedFileURL),
            [store.directory.standardizedFileURL, capture.fileURL.standardizedFileURL]
        )
        let values = try capture.fileURL.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(values.isExcludedFromBackup, true)
    }

    /// The launch sweep removes a planted leftover and never throws on a missing directory.
    func testPurgeRemovesALeftoverAndToleratesAMissingDirectory() throws {
        let root = try XCTUnwrap(base)
        let store = CameraCaptureStore(base: root)
        let leftover = try store.write(Data("left".utf8))

        CameraCaptureStore.purge(in: root)
        XCTAssertFalse(FileManager.default.fileExists(atPath: leftover.fileURL.path))

        CameraCaptureStore.purge(in: root)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.directory.path))
    }

    /// Discard only ever deletes inside the camera's own directory.
    func testDiscardRefusesAFileOutsideTheDirectory() throws {
        let root = try XCTUnwrap(base)
        let outside = root.appendingPathComponent("keep-me")
        try Data([9]).write(to: outside)
        let store = CameraCaptureStore(base: root)

        store.discard(CameraCapture(fileURL: outside, data: Data([9])))

        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.path))
    }
}

/// The protection classes a store applied, in order.
private final class ProtectionLog: @unchecked Sendable {
    private let lock = NSLock()
    private var applied: [(FileProtectionType, URL)] = []

    var entries: [(FileProtectionType, URL)] {
        lock.withLock { applied }
    }

    var record: CameraCaptureStore.ApplyProtection {
        { [self] protection, url in lock.withLock { applied.append((protection, url)) } }
    }
}
