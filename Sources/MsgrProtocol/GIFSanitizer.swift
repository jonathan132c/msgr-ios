import Foundation
import ImageIO
import MsgrCore
import UniformTypeIdentifiers

/// Prepares an animated GIF to be sealed (MSGR-5.15-IOS): the GIF counterpart of `ImageMetadataStripper`, so a GIF
/// keeps its animation instead of being flattened to a JPEG, and still carries nothing but its pixels and timing.
///
/// Invariants:
/// - Chosen by the BYTES (`GIF87a` / `GIF89a` magic, then ImageIO must call them `com.compuserve.gif`), never by a
///   declared MIME type or extension — a mislabeled GIF from Files is still sanitized, and a file merely CLAIMING to be
///   a GIF goes through the JPEG stripper (or is refused) like any other image.
/// - Every frame is DECODED and re-encoded through `CGImageDestination` as a new GIF: the only properties written are
///   each frame's delay and the file's loop count. Comment, application (other than the loop count ImageIO itself
///   writes) and plain-text extensions, XMP and any other metadata of the original are never copied.
/// - A frame that does not decode refuses the whole GIF (`.undecodable`): nothing half-decoded is ever sent.
/// - The long edge is at most `maxPixel` (2048 px), like every other image; a smaller GIF keeps its size.
/// - ImageIO only: builds and tests on macOS.
public enum GIFSanitizer {
    /// The content type a sanitized GIF is sent as (inside the encrypted content document only).
    public static let contentType = "image/gif"

    private static let magics = [Data("GIF87a".utf8), Data("GIF89a".utf8)]

    /// True when `data` starts with a GIF signature.
    public static func isGIF(_ data: Data) -> Bool {
        magics.contains { data.starts(with: $0) }
    }

    public static func sanitize(
        _ data: Data,
        maxPixel: Int = AttachmentLimits.maxImagePixel
    ) throws(ImageStripError) -> StrippedImage {
        guard isGIF(data),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) as String? == UTType.gif.identifier
        else { throw .undecodable }
        let count = CGImageSourceGetCount(source)
        guard count > 0,
              let first = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = first[kCGImagePropertyPixelWidth] as? Int,
              let height = first[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0
        else { throw .undecodable }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: min(max(width, height), max(maxPixel, 1)),
        ]
        var frames: [(image: CGImage, delay: Double)] = []
        for index in 0 ..< count {
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary) else {
                throw .undecodable
            }
            frames.append((image, delay(source, at: index)))
        }

        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output as CFMutableData,
            UTType.gif.identifier as CFString,
            frames.count,
            nil
        ) else { throw .encodeFailed }
        if let loopCount = loopCount(source) {
            let loop: [CFString: Any] = [kCGImagePropertyGIFLoopCount: loopCount]
            CGImageDestinationSetProperties(destination, [kCGImagePropertyGIFDictionary: loop] as CFDictionary)
        }
        for frame in frames {
            let timing: [CFString: Any] = [kCGImagePropertyGIFDelayTime: frame.delay]
            CGImageDestinationAddImage(
                destination,
                frame.image,
                [kCGImagePropertyGIFDictionary: timing] as CFDictionary
            )
        }
        guard CGImageDestinationFinalize(destination), let image = frames.first?.image else { throw .encodeFailed }
        return StrippedImage(data: output as Data, width: image.width, height: image.height)
    }

    /// A frame's delay in seconds: the unclamped value when the GIF states one, else ImageIO's clamped one, else 0.
    static func delay(_ source: CGImageSource, at index: Int) -> Double {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        let gif = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        if let unclamped = gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double, unclamped > 0 {
            return unclamped
        }
        return gif?[kCGImagePropertyGIFDelayTime] as? Double ?? 0
    }

    /// The GIF's stated loop count (0 = forever); nil when it states none (it then plays once, and so does the copy).
    static func loopCount(_ source: CGImageSource) -> Int? {
        let properties = CGImageSourceCopyProperties(source, nil) as? [CFString: Any]
        let gif = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        return gif?[kCGImagePropertyGIFLoopCount] as? Int
    }
}
