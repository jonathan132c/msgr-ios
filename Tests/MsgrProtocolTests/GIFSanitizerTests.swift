import CoreGraphics
import Foundation
import ImageIO
import MsgrCore
@testable import MsgrProtocol
import UniformTypeIdentifiers
import XCTest

/// MSGR-5.15-IOS: the committed two-frame GIF (Tests/Fixtures/animated.gif: 10 / 20 cs delays, loops 3 times, a
/// `msgr-secret-comment` comment extension) comes out of `GIFSanitizer` still a GIF with both frames, their delays and
/// the loop count — and without the comment. Bytes that only claim to be a GIF are refused.
final class GIFSanitizerTests: XCTestCase {
    private static let comment = Data("msgr-secret-comment".utf8)

    func testAnAnimatedGIFKeepsItsFramesDelaysAndLoopCountButNotItsComment() throws {
        let original = try Data(contentsOf: AttachmentGIFSendTests.animatedGIF)
        // The fixture must really carry what the sanitizer removes, or the comment assertion would pass vacuously.
        XCTAssertNotNil(original.range(of: Self.comment), "the fixture lost its comment extension")

        let originalSource = try XCTUnwrap(CGImageSourceCreateWithData(original as CFData, nil))

        let sanitized = try GIFSanitizer.sanitize(original)

        // ImageIO's GIF writer stamps a GIF87a header; either signature is a GIF.
        XCTAssertTrue(GIFSanitizer.isGIF(sanitized.data))
        XCTAssertNil(sanitized.data.range(of: Self.comment), "the GIF comment survived")
        let source = try XCTUnwrap(CGImageSourceCreateWithData(sanitized.data as CFData, nil))
        XCTAssertEqual(CGImageSourceGetType(source) as String?, UTType.gif.identifier)
        XCTAssertEqual(CGImageSourceGetCount(source), 2, "the animation lost a frame")
        XCTAssertEqual(GIFSanitizer.delay(source, at: 0), 0.1, accuracy: 0.001)
        XCTAssertEqual(GIFSanitizer.delay(source, at: 1), 0.2, accuracy: 0.001)
        // ImageIO reads the NETSCAPE repeat count 3 as 4 plays; what matters is that the copy states the same.
        XCTAssertNotNil(GIFSanitizer.loopCount(originalSource))
        XCTAssertEqual(GIFSanitizer.loopCount(source), GIFSanitizer.loopCount(originalSource), "the loop count changed")
        let netscapeRepeatThree = Data("NETSCAPE2.0".utf8) + Data([0x03, 0x01, 0x03, 0x00])
        XCTAssertNotNil(sanitized.data.range(of: netscapeRepeatThree), "the copy does not repeat 3 times")
        XCTAssertEqual(sanitized.width, 1)
        XCTAssertEqual(sanitized.height, 1)
    }

    func testBytesThatOnlyClaimToBeAGIFAreRefused() {
        for bytes in [Data("GIF89a".utf8) + Data(repeating: 0xAB, count: 32), Data([0xFF, 0xD8, 0xFF]), Data()] {
            XCTAssertThrowsError(try GIFSanitizer.sanitize(bytes)) { error in
                XCTAssertEqual(error as? ImageStripError, .undecodable)
            }
        }
    }

    /// A GIF with more frames than the screen ever keeps is refused before any frame is decoded.
    func testAGIFWithTooManyFramesIsRefused() throws {
        let gif = Self.handEncodedGIF(frames: GIFDecodeBudget.maxFrames + 1)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(gif as CFData, nil))
        XCTAssertEqual(CGImageSourceGetCount(source), GIFDecodeBudget.maxFrames + 1, "the fixture lost frames")
        XCTAssertThrowsError(try GIFSanitizer.sanitize(gif)) { error in
            XCTAssertEqual(error as? ImageStripError, .tooLarge)
        }
    }

    /// Large frames are downscaled so every decoded frame together fits the send budget; all frames are kept.
    func testLargeFramesAreDownscaledToFitTheDecodedByteBudget() throws {
        let gif = try Self.solidGIF(side: 512, frames: 8)
        let budget = 8 * GIFDecodeBudget.frameBytes(width: 512, height: 512, longEdge: 200)
        let sanitized = try GIFSanitizer.sanitize(gif, maxDecodedBytes: budget)
        XCTAssertLessThanOrEqual(sanitized.width, 200, "the frames were not downscaled to the budget")
        XCTAssertGreaterThan(sanitized.width, 100)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(sanitized.data as CFData, nil))
        XCTAssertEqual(CGImageSourceGetCount(source), 8, "a frame was dropped")
    }

    /// A 1x1 GIF89a of `frames` frames, written byte by byte (ImageIO's own writer will not produce this many).
    private static func handEncodedGIF(frames: Int) -> Data {
        var gif = Data("GIF89a".utf8)
        gif += [0x01, 0x00, 0x01, 0x00, 0x80, 0x00, 0x00] // 1x1 screen, 2-color global table
        gif += [0x00, 0x00, 0x00, 0xFF, 0xFF, 0xFF]
        for _ in 0 ..< frames {
            gif += [0x21, 0xF9, 0x04, 0x00, 0x0A, 0x00, 0x00, 0x00] // 10 cs delay
            gif += [0x2C, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00]
            gif += [0x02, 0x02, 0x44, 0x01, 0x00]
        }
        gif.append(0x3B)
        return gif
    }

    private static func solidGIF(side: Int, frames: Int) throws -> Data {
        let context = try XCTUnwrap(CGContext(
            data: nil,
            width: side,
            height: side,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(red: 0.6, green: 0.4, blue: 0.2, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        let image = try XCTUnwrap(context.makeImage())
        let output = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(
            output as CFMutableData,
            UTType.gif.identifier as CFString,
            frames,
            nil
        ))
        let timing: [CFString: Any] = [kCGImagePropertyGIFDelayTime: 0.1]
        for _ in 0 ..< frames {
            CGImageDestinationAddImage(destination, image, [kCGImagePropertyGIFDictionary: timing] as CFDictionary)
        }
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return output as Data
    }

    func testOnlyTheGIFSignatureSelectsTheGIFPath() throws {
        XCTAssertTrue(GIFSanitizer.isGIF(Data("GIF87a".utf8)))
        let gif = try Data(contentsOf: AttachmentGIFSendTests.animatedGIF)
        let jpeg = try AttachmentFixture.photo(side: 8)
        XCTAssertTrue(GIFSanitizer.isGIF(gif))
        XCTAssertFalse(GIFSanitizer.isGIF(jpeg), "a JPEG took the GIF path")
        XCTAssertFalse(GIFSanitizer.isGIF(Data("image/gif".utf8)))
    }

    func testAGIFNameKeepsItsBaseAndBecomesDotGIF() {
        XCTAssertEqual(MessageSender.gifName("party.GIF"), "party.gif")
        XCTAssertEqual(MessageSender.gifName("loop"), "loop.gif")
        XCTAssertEqual(MessageSender.gifName(""), "animation.gif")
    }
}
