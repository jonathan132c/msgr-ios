import AVFoundation
@testable import MsgrCameraFeature
import XCTest

/// MSGR-31.4-IOS: a writer whose start failed is never started again — calling `startWriting` on a `.failed`
/// writer raises "Cannot call method when status is 3" and would crash the app on the clip's second frame.
final class MovieWriterStartTests: XCTestCase {
    func testAFailedStartIsNeverRetriedOnTheNextFrame() throws {
        let url = URL(fileURLWithPath: "/nonexistent-msgr-camera-\(UUID().uuidString)/clip.mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: CameraRecordingSettings.standard.videoOutputSettings()
        )
        writer.add(input)

        XCTAssertFalse(MovieWriterStart.start(writer, at: CMTime(value: 0, timescale: 30)))
        XCTAssertEqual(writer.status, .failed)
        XCTAssertFalse(MovieWriterStart.start(writer, at: CMTime(value: 1, timescale: 30)))
        XCTAssertEqual(writer.status, .failed)
    }

    func testAFreshWriterStartsOnce() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("msgr-movie-start-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let writer = try AVAssetWriter(outputURL: directory.appendingPathComponent("clip.mov"), fileType: .mov)
        let input = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: CameraRecordingSettings.standard.videoOutputSettings()
        )
        writer.add(input)

        XCTAssertTrue(MovieWriterStart.start(writer, at: .zero))
        XCTAssertEqual(writer.status, .writing)
        XCTAssertFalse(MovieWriterStart.start(writer, at: CMTime(value: 1, timescale: 30)))
        writer.cancelWriting()
    }
}
