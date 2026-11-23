import AVFoundation
import CoreVideo
import Foundation

/// MSGR-23.9-IOS: a real, tiny QuickTime movie (64 x 64, three H.264 frames at 10 fps) written by AVAssetWriter, for
/// the wiring tests that post a video through the production sender — which re-muxes every story video without its
/// metadata and refuses bytes that are not a movie. The same fixture as MsgrProtocolTests' (test targets share no
/// sources), without the location item.
enum StoryMovieFixture {
    enum Failure: Error {
        case writerFailed(String)
    }

    /// Writes the movie into a temporary file and returns its bytes.
    static func movie() async throws -> Data {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("story-fixture-\(UUID().uuidString).mov", isDirectory: false)
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let side = 64
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: side,
            AVVideoHeightKey: side,
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: side,
            kCVPixelBufferHeightKey as String: side,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw Failure.writerFailed(String(describing: writer.error)) }
        writer.startSession(atSourceTime: .zero)
        for frame in 0 ..< 3 {
            var made: CVPixelBuffer?
            CVPixelBufferCreate(kCFAllocatorDefault, side, side, kCVPixelFormatType_32BGRA, nil, &made)
            guard let buffer = made else { throw Failure.writerFailed("no pixel buffer") }
            while !input.isReadyForMoreMediaData {
                await Task.yield()
            }
            guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 10)) else {
                throw Failure.writerFailed(String(describing: writer.error))
            }
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw Failure.writerFailed(String(describing: writer.error)) }
        return try Data(contentsOf: url)
    }
}
