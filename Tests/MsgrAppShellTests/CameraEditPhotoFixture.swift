import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest

/// The edit round trips' photo (MSGR-31.16-IOS, shared with MSGR-31.17-IOS's Draw round trip): a 120 × 80 JPEG of four
/// solid quadrants (top-left red, top-right green, bottom-left blue, bottom-right yellow) carrying GPS, EXIF and TIFF
/// metadata, so the no-metadata assertions cannot pass vacuously, and the readers of what was sent.
enum CameraEditPhotoFixture {
    static func photoWithMetadata() throws -> Data {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 120, height: 80, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        // CoreGraphics' origin is bottom-left: the top half is y ≥ 40.
        let quadrants: [(CGRect, [CGFloat])] = [
            (CGRect(x: 0, y: 40, width: 60, height: 40), [1, 0, 0]),
            (CGRect(x: 60, y: 40, width: 60, height: 40), [0, 1, 0]),
            (CGRect(x: 0, y: 0, width: 60, height: 40), [0, 0, 1]),
            (CGRect(x: 60, y: 0, width: 60, height: 40), [1, 1, 0]),
        ]
        for (rect, color) in quadrants {
            context.setFillColor(red: color[0], green: color[1], blue: color[2], alpha: 1)
            context.fill(rect)
        }
        let properties: [CFString: Any] = [
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 52.5, kCGImagePropertyGPSLatitudeRef: "N"],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:01:02 03:04:05"],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "Test Phone"],
        ]
        let output = NSMutableData()
        let destination = try XCTUnwrap(
            CGImageDestinationCreateWithData(output as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil)
        )
        try CGImageDestinationAddImage(destination, XCTUnwrap(context.makeImage()), properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let data = output as Data
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let before = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        XCTAssertNotNil(before[kCGImagePropertyGPSDictionary], "the fixture must carry GPS, or this passes vacuously")
        XCTAssertNotNil(before[kCGImagePropertyTIFFDictionary], "the fixture must carry TIFF")
        return data
    }

    /// The quadrant colour 4 px inside each corner: top-left, top-right, bottom-right, bottom-left.
    static func corners(of image: CGImage) throws -> [String] {
        let width = image.width
        let height = image.height
        let points = [(4, 4), (width - 5, 4), (width - 5, height - 5), (4, height - 5)]
        return points.map { x, y in
            let rgb = pixel(of: image, x: x, y: y).map { $0 > 128 }
            switch rgb {
            case [true, false, false]: return "red"
            case [false, true, false]: return "green"
            case [false, false, true]: return "blue"
            case [true, true, false]: return "yellow"
            default: return "other"
            }
        }
    }

    /// The 8-bit red, green and blue of `image`'s pixel at (`x`, `y`), origin top-left.
    static func pixel(of image: CGImage, x: Int, y: Int) -> [Int] {
        let width = image.width
        let height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { buffer in
            CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            )?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        let index = (y * width + x) * 4
        return [Int(pixels[index]), Int(pixels[index + 1]), Int(pixels[index + 2])]
    }
}
