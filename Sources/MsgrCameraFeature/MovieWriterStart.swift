import AVFoundation

/// MSGR-31.4-IOS: a clip's writer starts on its first video frame, once. `AVAssetWriter.startWriting` raises an
/// Objective-C exception when called outside `.unknown`, so a writer whose start failed (disk full, unwritable URL:
/// status `.failed`) is never started again on a later frame — the clip then ends in `finish`'s `.noClip` failure.
enum MovieWriterStart {
    /// Starts `writer` and its session at `time`; false (and no call into the writer) unless it was never started.
    static func start(_ writer: AVAssetWriter, at time: CMTime) -> Bool {
        guard writer.status == .unknown, writer.startWriting() else { return false }
        writer.startSession(atSourceTime: time)
        return true
    }
}
