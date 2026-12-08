import Foundation
@testable import MsgrAppShell
import MsgrCameraFeature
import XCTest

/// MSGR-31.16-IOS: the DEBUG `ui-test-camera-store` probe counts the camera's capture directory — 0 when it is missing
/// or empty, one per capture — so CameraSendUITests' "the temporary directory is empty" reads a measured store state.
final class UITestCameraStoreProbeTests: XCTestCase {
    func testTheProbeCountsTheCapturesInTheStoreDirectory() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("UITestCameraStoreProbeTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let store = CameraCaptureStore(base: base)
        XCTAssertEqual(UITestCameraStoreProbe.fileCount(in: store.directory), 0, "a missing directory is not empty")

        let first = try store.write(Data("one".utf8))
        _ = try store.write(Data("two".utf8))
        XCTAssertEqual(UITestCameraStoreProbe.fileCount(in: store.directory), 2)

        store.discard(first)
        XCTAssertEqual(UITestCameraStoreProbe.fileCount(in: store.directory), 1)
    }
}
