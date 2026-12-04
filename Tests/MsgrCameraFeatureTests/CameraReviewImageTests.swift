import CoreGraphics
import Foundation
import ImageIO
@testable import MsgrCameraFeature
import UniformTypeIdentifiers
import XCTest

/// MSGR-31.2-IOS: the review decodes a screen-sized bitmap with the capture's EXIF orientation applied, never the
/// full-resolution sensor image.
final class CameraReviewImageTests: XCTestCase {
    func testALargeRotatedCaptureDecodesDownsampledAndUpright() throws {
        let data = try Self.jpeg(width: 4000, height: 3000, orientation: 6)

        let image = try XCTUnwrap(CameraReviewImage.decode(data))

        XCTAssertEqual(max(image.width, image.height), CameraReviewImage.maxPixelSize, "the review was not downsampled")
        XCTAssertGreaterThan(image.height, image.width, "the EXIF orientation was not applied")
    }

    func testASmallCaptureKeepsItsSize() throws {
        let image = try XCTUnwrap(CameraReviewImage.decode(Self.jpeg(width: 30, height: 40, orientation: 1)))
        XCTAssertEqual(image.width, 30)
        XCTAssertEqual(image.height, 40)
    }

    private static func jpeg(width: Int, height: Int, orientation: Int) throws -> Data {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try XCTUnwrap(context.makeImage())
        let output = NSMutableData()
        let destination = try XCTUnwrap(
            CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil)
        )
        let properties: [CFString: Any] = [kCGImagePropertyOrientation: orientation]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return output as Data
    }
}
