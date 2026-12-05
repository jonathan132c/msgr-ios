import AVFoundation
@testable import MsgrCameraFeature
import MsgrCore
import XCTest

/// MSGR-31.4-IOS (AC6): the recorder's CONFIGURED output — at most 1920 × 1080, 30 fps, at most 10 Mbit/s — as the
/// writer is handed it, and that a full minute at those ceilings fits under the relay's 100 MiB attachment cap. Real
/// encoder output on a device is not claimed here.
final class CameraRecordingSettingsTests: XCTestCase {
    func testTheRecordingIsAtMostTenEightyPAtThirtyFramesAndTenMegabits() {
        let settings = CameraRecordingSettings.standard
        XCTAssertLessThanOrEqual(settings.longEdge, 1920)
        XCTAssertLessThanOrEqual(settings.shortEdge, 1080)
        XCTAssertEqual(settings.framesPerSecond, 30)
        XCTAssertLessThanOrEqual(settings.maxVideoBitrate, 10_000_000)
        XCTAssertLessThanOrEqual(settings.videoBitrate, settings.maxVideoBitrate)
    }

    /// The writer's video dictionary carries exactly those numbers (a portrait 1080 × 1920 frame).
    func testTheWriterVideoSettingsEmbedTheLimits() throws {
        let settings = CameraRecordingSettings.standard
        let video = settings.videoOutputSettings()
        XCTAssertEqual(video[AVVideoCodecKey] as? String, AVVideoCodecType.h264.rawValue)
        XCTAssertEqual(video[AVVideoWidthKey] as? Int, 1080)
        XCTAssertEqual(video[AVVideoHeightKey] as? Int, 1920)
        let compression = try XCTUnwrap(video[AVVideoCompressionPropertiesKey] as? [String: Any])
        let bitrate = try XCTUnwrap(compression[AVVideoAverageBitRateKey] as? Int)
        XCTAssertLessThanOrEqual(bitrate, 10_000_000)
        XCTAssertEqual(compression[AVVideoExpectedSourceFrameRateKey] as? Int, 30)

        let audio = settings.audioOutputSettings()
        XCTAssertEqual(audio[AVFormatIDKey] as? AudioFormatID, kAudioFormatMPEG4AAC)
        XCTAssertEqual(audio[AVEncoderBitRateKey] as? Int, settings.audioBitrate)
    }

    /// 60 s at the video ceiling plus the audio track stays under the relay's 100 MiB cap.
    func testAMinuteAtTheCeilingsFitsUnderTheAttachmentCap() {
        let settings = CameraRecordingSettings.standard
        let minute = settings.worstCaseBytes(seconds: CameraRecording.limitSeconds)
        XCTAssertEqual(minute, 75_960_000)
        XCTAssertLessThan(minute, AttachmentLimits.maxCiphertextBytes)
        XCTAssertEqual(CameraRecording.limitSeconds, 60)
    }
}
