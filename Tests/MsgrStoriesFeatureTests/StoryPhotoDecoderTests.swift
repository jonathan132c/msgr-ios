import CoreGraphics
import Foundation
import ImageIO
@testable import MsgrStoriesFeature
import UniformTypeIdentifiers
import XCTest

/// MSGR-23.12-IOS: a peer's story photo is decoded with a bound — a declared canvas over 8192 px on either edge is
/// refused before any bitmap is made, and anything else is decoded straight to at most 2048 px on its long edge.
final class StoryPhotoDecoderTests: XCTestCase {
    private var root: URL?

    override func setUpWithError() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        self.root = root
    }

    override func tearDownWithError() throws {
        if let root {
            try FileManager.default.removeItem(at: root)
        }
    }

    func testASmallPhotoDecodesAtItsOwnSize() throws {
        let decoded = try XCTUnwrap(StoryPhotoDecoder.decode(png(width: 16, height: 12)))
        XCTAssertEqual(decoded.image.width, 16)
        XCTAssertEqual(decoded.image.height, 12)
    }

    func testALargePhotoIsDownscaledToTheSentLongEdge() throws {
        let decoded = try XCTUnwrap(StoryPhotoDecoder.decode(png(width: 4096, height: 8)))
        XCTAssertEqual(max(decoded.image.width, decoded.image.height), StoryPhotoDecoder.maxPixelSize)
    }

    func testACanvasOverTheDeclaredEdgeLimitIsRefused() throws {
        let wide = try png(width: StoryPhotoDecoder.maxDeclaredEdge + 1, height: 2)
        let tall = try png(width: 2, height: StoryPhotoDecoder.maxDeclaredEdge + 1)
        XCTAssertNil(StoryPhotoDecoder.decode(wide))
        XCTAssertNil(StoryPhotoDecoder.decode(tall))
    }

    func testBytesThatAreNoImageDecodeToNothing() throws {
        let url = try XCTUnwrap(root).appendingPathComponent("story.jpg")
        try Data("not an image".utf8).write(to: url)
        XCTAssertNil(StoryPhotoDecoder.decode(url))
    }

    /// A flat grey PNG of the given size: a few bytes on disk whatever canvas it declares.
    private func png(width: Int, height: Int) throws -> URL {
        let url = try XCTUnwrap(root).appendingPathComponent("\(width)x\(height).png")
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
        ))
        context.setFillColor(gray: 0.5, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try XCTUnwrap(context.makeImage())
        let destination = try XCTUnwrap(
            CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        )
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return url
    }
}
