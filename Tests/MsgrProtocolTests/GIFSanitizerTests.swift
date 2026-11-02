import Foundation
import ImageIO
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
