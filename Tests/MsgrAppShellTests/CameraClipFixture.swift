import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation

/// MSGR-31.18-IOS: the same tiny QuickTime clip as MsgrCameraFeatureTests' (test targets share no sources) — three
/// H.264 frames at 10 fps of one solid grey (luma 64), tagged with a `com.apple.quicktime.location.ISO6709` item so the
/// round trip's no-metadata check cannot pass vacuously.
enum CameraClipFixture {
    /// The location the fixture writes (Apple Park), and the substring the round trip looks for in sent bytes.
    static let location = "+37.3349-122.0090+010.000/"
    static let shade: UInt8 = 0x40

    enum Failure: Error {
        case writerFailed(String)
    }

    /// Writes the `width` × `height` clip into `directory` and returns its bytes.
    static func clip(in directory: URL, width: Int = 320, height: Int = 240) async throws -> Data {
        let url = directory.appendingPathComponent("clip-fixture-\(UUID().uuidString).mov", isDirectory: false)
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let item = AVMutableMetadataItem()
        item.identifier = .quickTimeMetadataLocationISO6709
        item.value = location as NSString
        item.dataType = kCMMetadataBaseDataType_UTF8 as String
        writer.metadata = [item]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw Failure.writerFailed(String(describing: writer.error)) }
        writer.startSession(atSourceTime: .zero)
        for frame in 0 ..< 3 {
            var made: CVPixelBuffer?
            CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, nil, &made)
            guard let buffer = made else { throw Failure.writerFailed("no pixel buffer") }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let base = CVPixelBufferGetBaseAddress(buffer) {
                memset(base, Int32(shade), CVPixelBufferGetBytesPerRow(buffer) * height)
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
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

    /// The first frame of the clip at `url`, its preferred transform applied.
    static func firstFrame(of url: URL) async throws -> CGImage {
        let asset = AVURLAsset(url: url, options: [AVURLAssetOverrideMIMETypeKey: "video/quicktime"])
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        return try await generator.image(at: .zero).image
    }

    /// How many pixels inside `region` (origin top-left) of `image` have a luma above `threshold`.
    static func brightPixels(in image: CGImage, region: CGRect, above threshold: Int) -> Int {
        let width = image.width
        let height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { buffer in
            CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            )?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        let clipped = region.intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard !clipped.isNull else { return 0 }
        var total = 0
        for y in Int(clipped.minY) ..< Int(clipped.maxY) {
            for x in Int(clipped.minX) ..< Int(clipped.maxX) {
                let index = (y * width + x) * 4
                let luma = (Int(pixels[index]) * 299 + Int(pixels[index + 1]) * 587 + Int(pixels[index + 2]) * 114)
                if luma / 1000 > threshold {
                    total += 1
                }
            }
        }
        return total
    }
}
