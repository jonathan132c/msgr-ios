import CoreGraphics
import Foundation
import ImageIO

/// Decodes a peer's decrypted story photo with a bound (MSGR-23.12-IOS). The author controls the bytes; the digest
/// check only proves they arrived intact. So ImageIO reads the file's declared size first and refuses a canvas over
/// `maxDeclaredEdge` on either edge (a small file that declares a huge canvas is a decompression bomb), then decodes
/// straight to at most `maxPixelSize` on the long edge — the size the send path already produces — never the full
/// bitmap. Called off the main actor.
enum StoryPhotoDecoder {
    /// The largest declared edge accepted, as the avatar decoder (MSGR-2.15-IOS).
    static let maxDeclaredEdge = 8192
    /// The decoded long edge: the 2048 px every sent photo is downscaled to (MSGR-5.5-IOS).
    static let maxPixelSize = 2048

    /// A decoded photo. `@unchecked Sendable` because a `CGImage` is immutable once created.
    struct Decoded: @unchecked Sendable {
        let image: CGImage
    }

    /// The photo at `url` downscaled to `maxPixelSize` (orientation applied), or nil when it does not decode or
    /// declares an edge over `maxDeclaredEdge`.
    static func decode(_ url: URL) -> Decoded? {
        let noCache: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, noCache as CFDictionary) else { return nil }
        return decode(source)
    }

    /// The same bounded decode over in-memory bytes: the composer's picked photo (MSGR-23.9-IOS).
    static func decode(_ data: Data, maxPixelSize: Int = maxPixelSize) -> Decoded? {
        let noCache: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, noCache as CFDictionary) else { return nil }
        return decode(source, maxPixelSize: maxPixelSize)
    }

    private static func decode(_ source: CGImageSource, maxPixelSize: Int = maxPixelSize) -> Decoded? {
        let noCache: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, noCache as CFDictionary)
              as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= maxDeclaredEdge, height <= maxDeclaredEdge
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: min(maxPixelSize, max(width, height)),
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map(Decoded.init)
    }
}
