import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Turns a picked photo into the avatar the profile stores (MSGR-2.9-IOS): a JPEG at most `maxPixelSize` on its long
/// edge, re-encoded through ImageIO, so no original metadata (location, camera, faces) survives and the sealed avatar
/// stays far below the server's 1 MiB cap. Platform-neutral (ImageIO), so `swift test` pins it on macOS.
public enum AvatarImage {
    /// The long edge of a stored avatar, in pixels.
    public static let maxPixelSize = 512
    /// The JPEG quality used.
    public static let quality = 0.8
    /// The largest JPEG kept; a photo that does not fit even resized is refused.
    public static let maxBytes = 512 * 1024

    /// The resized, metadata-free JPEG, or nil when `data` is not an image ImageIO can read (or does not fit).
    public static func jpeg(from data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output as CFMutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else { return nil }
        CGImageDestinationAddImage(
            destination,
            image,
            [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        )
        guard CGImageDestinationFinalize(destination), output.length <= maxBytes else { return nil }
        return output as Data
    }
}
