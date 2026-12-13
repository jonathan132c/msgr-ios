import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation

/// MSGR-31.18-IOS: a real, tiny QuickTime clip written by AVAssetWriter for the burn-in tests — three H.264 frames at
/// 10 fps of one solid grey `shade`, `width` × `height` as stored, an optional `preferredTransform` (a portrait clip is
/// stored landscape and turned by it) and, unless `location` is nil, a `com.apple.quicktime.location.ISO6709` item, so
/// a no-metadata check cannot pass vacuously.
enum CameraClipFixture {
    /// The location the fixture writes (Apple Park), and the substring a test looks for in sent bytes.
    static let location = "+37.3349-122.0090+010.000/"
    /// The fixture's grey (luma 64): text burned in white reads far brighter.
    static let shade: UInt8 = 0x40

    /// How long the writer's input may stay not-ready before the fixture gives up (MSGR-11.260-IOS). Three tiny frames
    /// are ready at once; only a stuck writer waits this long, and that fails the test instead of hanging the gate.
    static let readyBudget: Duration = .seconds(10)

    enum Failure: Error {
        /// The writer left `.writing` (failed or cancelled), with its error's description.
        case writerFailed(String)
        /// The writer is still `.writing` but its input never became ready within the budget.
        case inputNeverReady
    }

    /// Waits until the writer input is ready for more media (MSGR-11.260-IOS). Each pass checks, in order: ready, so
    /// return; the writer no longer `.writing`, so it failed (`writerFailed`, with its error) — a failed writer never
    /// makes its input ready again; the `deadline` passed, so `inputNeverReady`; otherwise yield and look again. The
    /// three probes are closures so a test drives each branch without a real writer.
    static func waitUntilReady(
        isReady: () -> Bool,
        status: () -> AVAssetWriter.Status,
        error: () -> Error?,
        deadline: ContinuousClock.Instant = .now + readyBudget
    ) async throws {
        while true {
            if isReady() {
                return
            }
            guard status() == .writing else { throw Failure.writerFailed(String(describing: error())) }
            guard ContinuousClock.now < deadline else { throw Failure.inputNeverReady }
            await Task.yield()
        }
    }

    /// Writes the clip into `directory` and returns its bytes.
    static func clip(
        in directory: URL,
        width: Int = 320,
        height: Int = 240,
        transform: CGAffineTransform = .identity,
        location: String? = CameraClipFixture.location
    ) async throws -> Data {
        let url = directory.appendingPathComponent("clip-fixture-\(UUID().uuidString).mov", isDirectory: false)
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        if let location {
            let item = AVMutableMetadataItem()
            item.identifier = .quickTimeMetadataLocationISO6709
            item.value = location as NSString
            item.dataType = kCMMetadataBaseDataType_UTF8 as String
            writer.metadata = [item]
        }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ])
        input.expectsMediaDataInRealTime = false
        input.transform = transform
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw Failure.writerFailed(String(describing: writer.error)) }
        writer.startSession(atSourceTime: .zero)
        for frame in 0 ..< 3 {
            let buffer = try pixelBuffer(width: width, height: height)
            try await waitUntilReady(
                isReady: { input.isReadyForMoreMediaData }, status: { writer.status }, error: { writer.error }
            )
            guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 10)) else {
                throw Failure.writerFailed(String(describing: writer.error))
            }
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw Failure.writerFailed(String(describing: writer.error)) }
        return try Data(contentsOf: url)
    }

    /// The frame of the clip at `url` shown at `seconds` (its preferred transform applied), exactly at that time.
    static func frame(of url: URL, at seconds: Double) async throws -> CGImage {
        let asset = AVURLAsset(url: url, options: [AVURLAssetOverrideMIMETypeKey: "video/quicktime"])
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        return try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
    }

    /// A clockwise quarter turn of a stored frame `height` tall, as a camera records a portrait clip: shown
    /// `height` × width.
    static func portrait(height: Int) -> CGAffineTransform {
        CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: CGFloat(height), ty: 0)
    }

    private static func pixelBuffer(width: Int, height: Int) throws -> CVPixelBuffer {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, nil, &made)
        guard let buffer = made else { throw Failure.writerFailed("no pixel buffer") }
        CVPixelBufferLockBaseAddress(buffer, [])
        if let base = CVPixelBufferGetBaseAddress(buffer) {
            memset(base, Int32(shade), CVPixelBufferGetBytesPerRow(buffer) * height)
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        return buffer
    }
}
