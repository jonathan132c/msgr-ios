import AVFoundation
import CoreVideo
import Foundation

/// MSGR-23.9-IOS: a real, tiny QuickTime movie (64 x 64, three H.264 frames at 10 fps) written by AVAssetWriter and,
/// unless `location` is nil, tagged with a `com.apple.quicktime.location.ISO6709` item — what a library video taken
/// on a phone carries. The story send path must upload it without that location.
enum StoryMovieFixture {
    /// The location the fixture writes (Apple Park), and the substring the tests look for in uploaded bytes.
    static let location = "+37.3349-122.0090+010.000/"

    enum Failure: Error {
        case writerFailed(String)
    }

    /// Writes the movie into `directory` and returns its bytes.
    static func movie(in directory: URL, location: String? = StoryMovieFixture.location) async throws -> Data {
        let url = directory.appendingPathComponent("fixture-\(UUID().uuidString).mov", isDirectory: false)
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        if let location {
            let item = AVMutableMetadataItem()
            item.identifier = .quickTimeMetadataLocationISO6709
            item.value = location as NSString
            item.dataType = kCMMetadataBaseDataType_UTF8 as String
            writer.metadata = [item]
        }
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
            let buffer = try pixelBuffer(side: side, shade: UInt8(frame * 80))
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

    private static func pixelBuffer(side: Int, shade: UInt8) throws -> CVPixelBuffer {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, side, side, kCVPixelFormatType_32BGRA, nil, &made)
        guard let buffer = made else { throw Failure.writerFailed("no pixel buffer") }
        CVPixelBufferLockBaseAddress(buffer, [])
        if let base = CVPixelBufferGetBaseAddress(buffer) {
            memset(base, Int32(shade), CVPixelBufferGetBytesPerRow(buffer) * side)
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        return buffer
    }
}
