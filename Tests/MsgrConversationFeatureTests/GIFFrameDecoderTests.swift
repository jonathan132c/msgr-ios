import CoreGraphics
import Foundation
@testable import MsgrConversationFeature
import XCTest

/// MSGR-5.15-IOS AC2 / AC3: the committed two-frame GIF (Tests/Fixtures/animated.gif: 10 / 20 cs, repeats 3 times)
/// decodes to both frames with their delays and its loop count — the animated component's input — and bytes that do
/// not decode as a GIF yield nil (the screen's generic file fallback), without trapping. This is decoded-animation
/// evidence, not a measured layout or pixel claim.
final class GIFFrameDecoderTests: XCTestCase {
    static var animatedGIF: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/animated.gif")
    }

    func testTheAnimatedFixtureDecodesToItsFramesDelaysAndLoopCount() throws {
        let animation = try XCTUnwrap(GIFFrameDecoder.decode(Data(contentsOf: Self.animatedGIF)))
        XCTAssertEqual(animation.frames.count, 2, "the GIF did not decode as an animation")
        XCTAssertEqual(animation.frames[0].delay, 0.1, accuracy: 0.001)
        XCTAssertEqual(animation.frames[1].delay, 0.2, accuracy: 0.001)
        XCTAssertEqual(animation.duration, 0.3, accuracy: 0.001)
        // ImageIO reads the NETSCAPE "repeat 3 times" as 4 plays.
        XCTAssertEqual(animation.loopCount, 4)
        XCTAssertEqual(animation.frames[0].image.width, 1)
    }

    func testMalformedBytesDoNotDecode() {
        let malformed = [
            Data("GIF89a".utf8),
            Data("GIF89a".utf8) + Data(repeating: 0xAB, count: 64),
            Data("GIF87a".utf8) + Data([0x01, 0x00, 0x01, 0x00, 0x80, 0x00, 0x00]),
            Data("not a gif at all".utf8),
            Data([0xFF, 0xD8, 0xFF, 0xE0]),
            Data(),
        ]
        for bytes in malformed {
            XCTAssertNil(GIFFrameDecoder.decode(bytes), "malformed bytes decoded: \(Array(bytes.prefix(8)))")
        }
    }

    func testATruncatedFixtureDoesNotDecodeAsAnAnimation() throws {
        let gif = try Data(contentsOf: Self.animatedGIF)
        XCTAssertNil(GIFFrameDecoder.decode(gif.prefix(13)), "a header-only GIF decoded")
    }

    /// Playback: frame 0 for its 0.1 s, frame 1 for 0.2 s, looping until every play finished, then the last frame.
    func testTheFrameOnScreenFollowsTheDelaysAndTheLoopCount() throws {
        let animation = try XCTUnwrap(GIFFrameDecoder.decode(Data(contentsOf: Self.animatedGIF)))
        XCTAssertEqual(animation.frameIndex(at: 0), 0)
        XCTAssertEqual(animation.frameIndex(at: 0.05), 0)
        XCTAssertEqual(animation.frameIndex(at: 0.15), 1)
        XCTAssertEqual(animation.frameIndex(at: 0.35), 0, "the animation did not loop")
        XCTAssertEqual(animation.frameIndex(at: 0.3 * 4 + 0.05), 1, "the animation kept playing past its loop count")
        let forever = GIFAnimation(frames: animation.frames, loopCount: 0)
        XCTAssertEqual(forever.frameIndex(at: 0.3 * 100 + 0.05), 0, "a forever GIF stopped")
        let once = GIFAnimation(frames: animation.frames, loopCount: nil)
        XCTAssertEqual(once.frameIndex(at: 0.35), 1, "a GIF without a loop count played twice")
    }
}
