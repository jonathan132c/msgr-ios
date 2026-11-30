import Foundation
import ImageIO
import MsgrCore
import UniformTypeIdentifiers

/// An image ready to be sealed: re-encoded JPEG bytes and their pixel size.
public struct StrippedImage: Equatable, Sendable {
    public let data: Data
    public let width: Int
    public let height: Int

    public init(data: Data, width: Int, height: Int) {
        self.data = data
        self.width = width
        self.height = height
    }
}

/// Why an image could not be prepared. Payload-free.
public enum ImageStripError: Error, Equatable, Sendable {
    /// ImageIO could not decode the bytes as an image.
    case undecodable
    /// The JPEG could not be written.
    case encodeFailed
    /// An animated GIF has more frames or a larger canvas than may be decoded (`GIFDecodeBudget`, MSGR-5.15-IOS).
    case tooLarge
}

/// Removes every piece of metadata from a photo before it is encrypted (MSGR-5.5-IOS): the send path calls it for
/// EVERY `image/*` attachment, so no UI path can skip it.
///
/// Invariants:
/// - The image is DECODED to a `CGImage` and re-encoded as JPEG with `CGImageDestinationAddImage(…, nil)`: no
///   properties dictionary is ever passed, so GPS, EXIF (DateTimeOriginal, camera, lens), TIFF, IPTC, XMP and maker
///   notes are never copied. The only destination property is the lossy-compression quality.
/// - ImageIO's JPEG writer still synthesizes an Exif block of its own (color space, pixel dimensions), so the encoded
///   bytes then pass through `JPEGMetadataFilter`, which cuts every APP1 / APP3–APP15 / COM segment and every APP2
///   segment that is not the ICC color profile: what is sent is JFIF, the color profile and the pixels — nothing else.
/// - The EXIF orientation is BAKED IN (`kCGImageSourceCreateThumbnailWithTransform`) before it is dropped, so a
///   portrait photo does not arrive rotated.
/// - The long edge is at most `maxPixel` (2048 px, standard quality); a smaller image keeps its size.
/// - ImageIO only: builds and tests on macOS.
public enum ImageMetadataStripper {
    /// The JPEG quality of the re-encoded image.
    public static let quality = 0.85

    /// True when ImageIO recognises `data` as an image format (by its bytes, never a declared MIME type or extension).
    public static func isImage(_ data: Data) -> Bool {
        CGImageSourceCreateWithData(data as CFData, nil).map(isImage) ?? false
    }

    /// True when the file at `url` is an image by its bytes. ImageIO reads only the header it needs.
    public static func isImage(at url: URL) -> Bool {
        CGImageSourceCreateWithURL(url as CFURL, nil).map(isImage) ?? false
    }

    private static func isImage(_ source: CGImageSource) -> Bool {
        guard let identifier = CGImageSourceGetType(source) as String?,
              let type = UTType(identifier)
        else { return false }
        return type.conforms(to: .image)
    }

    public static func strip(
        _ data: Data,
        maxPixel: Int = AttachmentLimits.maxImagePixel
    ) throws(ImageStripError) -> StrippedImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { throw .undecodable }
        return try strip(source, maxPixel: maxPixel)
    }

    public static func strip(at url: URL, maxPixel: Int) throws(ImageStripError) -> StrippedImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw .undecodable }
        return try strip(source, maxPixel: maxPixel)
    }

    private static func strip(_ source: CGImageSource, maxPixel: Int) throws(ImageStripError) -> StrippedImage {
        guard CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0
        else { throw .undecodable }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: min(max(width, height), max(maxPixel, 1)),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw .undecodable
        }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output as CFMutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else { throw .encodeFailed }
        CGImageDestinationSetProperties(
            destination,
            [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        )
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination),
              let filtered = JPEGMetadataFilter.removingMetadata(from: output as Data)
        else { throw .encodeFailed }
        return StrippedImage(data: filtered, width: image.width, height: image.height)
    }
}

/// Cuts metadata segments out of a JPEG byte stream: keeps SOI, APP0 (JFIF), APP2 `ICC_PROFILE` and every non-APP
/// marker segment up to the start of scan, after which the entropy-coded data is copied verbatim. Drops APP1 (Exif,
/// XMP), every other APP2 (FlashPix, MPF), APP3–APP15 and COM. Nil for bytes that are not a well-formed JPEG header.
enum JPEGMetadataFilter {
    private static let iccIdentifier = Data("ICC_PROFILE\u{0}".utf8)

    static func removingMetadata(from jpeg: Data) -> Data? {
        let bytes = [UInt8](jpeg)
        guard bytes.count >= 4, bytes[0] == 0xFF, bytes[1] == 0xD8 else { return nil }
        var output = Data([0xFF, 0xD8])
        var index = 2
        while index + 1 < bytes.count {
            guard bytes[index] == 0xFF else { return nil }
            let marker = bytes[index + 1]
            if marker == 0xFF {
                // Fill byte before a marker.
                index += 1
                continue
            }
            if marker == 0x01 || (0xD0 ... 0xD7).contains(marker) {
                output.append(contentsOf: bytes[index ... index + 1])
                index += 2
                continue
            }
            guard index + 3 < bytes.count else { return nil }
            let length = Int(bytes[index + 2]) << 8 | Int(bytes[index + 3])
            let end = index + 2 + length
            guard length >= 2, end <= bytes.count else { return nil }
            if marker == 0xDA {
                // Start of scan: the rest is image data (and EOI).
                output.append(contentsOf: bytes[index...])
                return output
            }
            if keeps(marker: marker, payload: bytes[index + 4 ..< end]) {
                output.append(contentsOf: bytes[index ..< end])
            }
            index = end
        }
        return nil
    }

    private static func keeps(marker: UInt8, payload: ArraySlice<UInt8>) -> Bool {
        switch marker {
        case 0xE0: true
        case 0xE2: payload.starts(with: iccIdentifier)
        case 0xE1, 0xE3 ... 0xEF, 0xFE: false
        default: true
        }
    }
}
