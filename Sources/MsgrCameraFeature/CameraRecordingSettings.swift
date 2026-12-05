import AVFoundation
import Foundation

/// What a clip is recorded at (MSGR-31.4-IOS): at most 1920 × 1080 at 30 fps with an 8 Mbit/s average video bitrate,
/// budgeted at 10 Mbit/s, so a 60 s clip (`CameraRecording.limitSeconds`) fits under the relay's 100 MiB attachment
/// cap (MsgrCore `AttachmentLimits`).
/// Pure, so CameraRecordingSettingsTests asserts the CONFIGURED output on any Mac; `LiveCameraCapture` hands
/// `videoOutputSettings` / `audioOutputSettings` to its `AVAssetWriterInput`s unchanged.
public struct CameraRecordingSettings: Equatable, Sendable {
    /// The frame's long edge, in pixels (1920: 1080p).
    public let longEdge: Int
    /// The frame's short edge, in pixels (1080).
    public let shortEdge: Int
    /// Frames per second.
    public let framesPerSecond: Int
    /// The size budget's video rate, in bits per second (10 Mbit/s): what `worstCaseBytes` sizes a clip at. It is NOT
    /// handed to the writer — AVFoundation has no peak-bitrate output-settings key, so the encoder is held only to its
    /// average (`videoBitrate`), and this figure leaves 25 % headroom above that average for high-motion peaks.
    public let maxVideoBitrate: Int
    /// The encoder's average target (the only rate the writer is given), under `maxVideoBitrate`.
    public let videoBitrate: Int
    /// The AAC audio track's bitrate (only when the microphone is allowed).
    public let audioBitrate: Int

    /// The one configuration every clip uses.
    public static let standard = CameraRecordingSettings(
        longEdge: 1920,
        shortEdge: 1080,
        framesPerSecond: 30,
        maxVideoBitrate: 10_000_000,
        videoBitrate: 8_000_000,
        audioBitrate: 128_000
    )

    /// The writer's video settings: H.264 at `shortEdge` × `longEdge` (the portrait frame the capture connection is
    /// rotated to), `videoBitrate` average, `framesPerSecond` expected, one key frame a second.
    public func videoOutputSettings() -> [String: Any] {
        [
            AVVideoCodecKey: AVVideoCodecType.h264.rawValue,
            AVVideoWidthKey: shortEdge,
            AVVideoHeightKey: longEdge,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: videoBitrate,
                AVVideoExpectedSourceFrameRateKey: framesPerSecond,
                AVVideoMaxKeyFrameIntervalKey: framesPerSecond,
            ],
        ]
    }

    /// The writer's audio settings: mono AAC at `audioBitrate`.
    public func audioOutputSettings() -> [String: Any] {
        [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVNumberOfChannelsKey: 1,
            AVSampleRateKey: 44100,
            AVEncoderBitRateKey: audioBitrate,
        ]
    }

    /// The most a clip `seconds` long can weigh at the ceilings (video at `maxVideoBitrate` plus the audio track), in
    /// bytes, before the container's few kilobytes.
    public func worstCaseBytes(seconds: Int) -> Int64 {
        Int64(seconds) * Int64(maxVideoBitrate + audioBitrate) / 8
    }
}

/// The recording rules (MSGR-31.4-IOS): one minute at most, the "10 seconds left" warning, and the timer's text.
public enum CameraRecording {
    /// A clip stops by itself here and goes to review.
    public static let limitSeconds = 60
    /// The elapsed second at which the live region warns that time is almost up (00:50).
    public static let warningSeconds = 50
    /// One tick of the recording clock.
    public static let tick: Duration = .seconds(1)
}
