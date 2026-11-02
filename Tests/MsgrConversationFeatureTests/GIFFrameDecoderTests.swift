import CoreGraphics
import Foundation
import ImageIO
@testable import MsgrConversationFeature
import UniformTypeIdentifiers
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

    /// A peer's small GIF with a large canvas and many frames must not decode into a multi-hundred-MiB frame array:
    /// what the decoder keeps stays within its decoded-byte budget, however many frames the canvas carries.
    func testALargeCanvasWithManyFramesStaysWithinTheDecodedByteBudget() throws {
        let gif = try GIFTestImages.solid(side: 1024, frames: 40)
        let animation = try XCTUnwrap(GIFFrameDecoder.decode(gif), "a valid large GIF did not decode")
        XCTAssertEqual(animation.frames.count, 40, "frames were dropped instead of downscaled")
        let decoded = animation.frames.reduce(0) { $0 + $1.image.bytesPerRow * $1.image.height }
        XCTAssertEqual(GIFFrameDecoder.maxDecodedBytes, 64 * 1_048_576)
        XCTAssertLessThanOrEqual(
            decoded,
            GIFFrameDecoder.maxDecodedBytes,
            "the decoded frames exceed the budget: \(decoded) bytes"
        )
        XCTAssertLessThan(animation.frames[0].image.width, 1024, "the frames were not downscaled to fit")
    }

    /// A decode whose task was cancelled (the row scrolled away) stops and yields nothing.
    func testACancelledDecodeYieldsNothing() async throws {
        let gif = try Data(contentsOf: Self.animatedGIF)
        let task = Task.detached { () -> GIFAnimation? in
            withUnsafeCurrentTask { $0?.cancel() }
            return GIFFrameDecoder.decode(gif)
        }
        let result = await task.value
        XCTAssertNil(result, "a cancelled decode still produced frames")
    }

    /// A finite GIF stops needing redraws once every play finished; a forever GIF never does.
    func testPlaybackEndsAfterEveryPlayOfAFiniteGIF() throws {
        let animation = try XCTUnwrap(GIFFrameDecoder.decode(Data(contentsOf: Self.animatedGIF)))
        XCTAssertEqual(try XCTUnwrap(animation.playbackEnd), 0.3 * 4, accuracy: 0.001)
        XCTAssertEqual(animation.shortestDelay, 0.1, accuracy: 0.001)
        XCTAssertNil(GIFAnimation(frames: animation.frames, loopCount: 0).playbackEnd, "a forever GIF ended")
        XCTAssertEqual(GIFAnimation(frames: animation.frames, loopCount: nil).playbackEnd ?? -1, 0.3, accuracy: 0.001)
        XCTAssertEqual(GIFAnimation(frames: [animation.frames[0]], loopCount: 0).playbackEnd, 0)
        // A tap replays the GIF; it is never announced as opening the (still) photo viewer.
        XCTAssertEqual(ConversationPresenter.replayGIFHint, "Plays the GIF again")
        XCTAssertNotEqual(ConversationPresenter.replayGIFHint, ConversationPresenter.openPhotoHint)
    }

    /// MSGR-11.81-IOS: with Reduce Motion on only the first frame shows and a tap restarts nothing visible, so the
    /// GIF announces no replay hint; with it off the hint is exactly the replay hint.
    func testTheReplayHintIsNotAnnouncedUnderReduceMotion() {
        XCTAssertTrue(
            ConversationPresenter.gifHint(reduceMotion: true).isEmpty,
            "a still GIF under Reduce Motion still announces a replay"
        )
        XCTAssertEqual(ConversationPresenter.gifHint(reduceMotion: false), ConversationPresenter.replayGIFHint)
    }
}

/// GIFs built in memory with ImageIO for the decoder's size tests.
enum GIFTestImages {
    static func solid(side: Int, frames: Int) throws -> Data {
        let context = try XCTUnwrap(CGContext(
            data: nil,
            width: side,
            height: side,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 1))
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
}
