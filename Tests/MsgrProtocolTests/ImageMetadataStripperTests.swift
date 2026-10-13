import CoreGraphics
import Foundation
import ImageIO
@testable import MsgrProtocol
import UniformTypeIdentifiers
import XCTest

/// AC2: a JPEG carrying a GPS dictionary and an EXIF DateTimeOriginal (Tests/Fixtures/gps-exif.jpg, committed) comes
/// out of the stripper with neither, at the same pixel size; a large image is downscaled to a 2048 px long edge.
final class ImageMetadataStripperTests: XCTestCase {
    private static var fixture: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/gps-exif.jpg")
    }

    private static func properties(_ data: Data) throws -> [CFString: Any] {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        return try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    }

    func testGPSAndEXIFAreRemovedAndTheSizeIsKept() throws {
        let original = try Data(contentsOf: Self.fixture)
        let before = try Self.properties(original)
        // The fixture must really carry what the stripper removes, or this test would pass vacuously.
        XCTAssertNotNil(before[kCGImagePropertyGPSDictionary], "the fixture lost its GPS dictionary")
        let exif = try XCTUnwrap(before[kCGImagePropertyExifDictionary] as? [CFString: Any])
        XCTAssertNotNil(exif[kCGImagePropertyExifDateTimeOriginal], "the fixture lost its DateTimeOriginal")

        let stripped = try ImageMetadataStripper.strip(original)
        let after = try Self.properties(stripped.data)

        XCTAssertNil(after[kCGImagePropertyGPSDictionary])
        XCTAssertNil(after[kCGImagePropertyExifDictionary])
        XCTAssertNil(after[kCGImagePropertyTIFFDictionary], "the camera make (TIFF) survived")
        XCTAssertEqual(after[kCGImagePropertyPixelWidth] as? Int, before[kCGImagePropertyPixelWidth] as? Int)
        XCTAssertEqual(after[kCGImagePropertyPixelHeight] as? Int, before[kCGImagePropertyPixelHeight] as? Int)
        XCTAssertEqual(stripped.width, 64)
        XCTAssertEqual(stripped.height, 48)
        XCTAssertNil(
            stripped.data.range(of: Data("msgr-fixture".utf8)),
            "a metadata string is still in the bytes"
        )
    }

    func testALargeImageIsDownscaledToTheLongEdge() throws {
        let large = try Self.jpeg(width: 4000, height: 3000)
        let stripped = try ImageMetadataStripper.strip(large)
        XCTAssertEqual(stripped.width, 2048)
        XCTAssertEqual(stripped.height, 1536)
        let after = try Self.properties(stripped.data)
        XCTAssertEqual(after[kCGImagePropertyPixelWidth] as? Int, 2048)
    }

    func testTheOrientationIsBakedIntoThePixels() throws {
        // Stored landscape 40 x 20 with EXIF orientation 6 (rotate 90° clockwise to display): displayed 20 x 40.
        let rotated = try Self.jpeg(width: 40, height: 20, orientation: 6)
        let stripped = try ImageMetadataStripper.strip(rotated)
        XCTAssertEqual(stripped.width, 20)
        XCTAssertEqual(stripped.height, 40)
        XCTAssertNotEqual(try Self.properties(stripped.data)[kCGImagePropertyOrientation] as? Int, 6)
    }

    /// A photo picked from Files without (or with the wrong) extension is declared `application/octet-stream`: the
    /// send path must recognise the bytes as an image and strip them anyway, as data and as a file.
    func testAnImageDeclaredAsAnotherTypeIsStillStripped() throws {
        let original = try Data(contentsOf: Self.fixture)
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("msgr-sniff-\(UUID().uuidString)")
        try original.write(to: copy)
        defer { try? FileManager.default.removeItem(at: copy) }

        for content in [OutgoingAttachmentSource.Content.data(original), .file(copy)] {
            let prepared = try MessageSender.prepare(
                OutgoingAttachmentSource(
                    content: content,
                    contentType: "application/octet-stream",
                    fileName: "IMG_0001",
                    durationMs: nil,
                    viewOnce: false
                )
            )
            guard case let .data(sent) = prepared.content else {
                return XCTFail("an image was sent unprocessed from its file")
            }
            XCTAssertNil(try Self.properties(sent)[kCGImagePropertyGPSDictionary], "GPS survived a mislabelled image")
            XCTAssertEqual(prepared.contentType, "image/jpeg")
            XCTAssertEqual(prepared.fileName, "IMG_0001.jpg")
        }

        let pdf = Data("%PDF-1.4 not an image".utf8)
        let passthrough = try MessageSender.prepare(
            OutgoingAttachmentSource(
                content: .data(pdf),
                contentType: "application/pdf",
                fileName: "a.pdf",
                durationMs: nil,
                viewOnce: false
            )
        )
        XCTAssertEqual(passthrough.contentType, "application/pdf")
        guard case let .data(kept) = passthrough.content else { return XCTFail("non-image content changed shape") }
        XCTAssertEqual(kept, pdf)
    }

    func testBytesThatAreNotAnImageAreRefused() {
        XCTAssertThrowsError(try ImageMetadataStripper.strip(Data("not an image".utf8))) {
            XCTAssertEqual($0 as? ImageStripError, .undecodable)
        }
    }

    /// A flat-colored JPEG of `width` x `height`, optionally tagged with an EXIF orientation.
    static func jpeg(width: Int, height: Int, orientation: Int? = nil) throws -> Data {
        let context = try XCTUnwrap(
            CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            )
        )
        context.setFillColor(CGColor(red: 0.2, green: 0.6, blue: 0.4, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try XCTUnwrap(context.makeImage())
        let output = NSMutableData()
        let destination = try XCTUnwrap(
            CGImageDestinationCreateWithData(output as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil)
        )
        let properties: [CFString: Any] = orientation.map { [kCGImagePropertyOrientation: $0] } ?? [:]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return output as Data
    }
}
