import CoreGraphics
import Foundation
import ImageIO
import MsgrCore
import UniformTypeIdentifiers

/// One decoded animated GIF (MSGR-5.15-IOS): its frames, each frame's display time and how often it plays.
/// `@unchecked Sendable` because a `CGImage` is immutable once created and every stored property is a `let`.
public struct GIFAnimation: Equatable, @unchecked Sendable {
    /// One frame and how long it stays on screen, in seconds.
    public struct Frame: Equatable {
        public let image: CGImage
        public let delay: Double
    }

    public let frames: [Frame]
    /// How many times the animation plays, as ImageIO reads it: 0 = forever; nil when the GIF states none (it then
    /// plays once, as browsers play it).
    public let loopCount: Int?

    /// One pass through every frame, in seconds.
    public var duration: Double {
        frames.reduce(0) { $0 + $1.delay }
    }

    /// The shortest time any frame stays on screen: the view never needs to redraw more often than this.
    public var shortestDelay: Double {
        frames.map(\.delay).min() ?? GIFFrameDecoder.defaultDelay
    }

    /// Seconds after playback started from which the LAST frame is held for good: nil while the GIF loops forever,
    /// 0 when nothing ever animates (a single frame or no duration).
    public var playbackEnd: TimeInterval? {
        let total = duration
        guard frames.count > 1, total > 0 else { return 0 }
        let plays = loopCount ?? 1
        return plays > 0 ? total * Double(plays) : nil
    }

    /// The frame on screen `elapsed` seconds after playback started: looping forever for `loopCount` 0, otherwise
    /// holding the LAST frame once every play finished. Never out of bounds; 0 for a single frame.
    public func frameIndex(at elapsed: TimeInterval) -> Int {
        let total = duration
        guard frames.count > 1, total > 0, elapsed > 0 else { return 0 }
        if let end = playbackEnd, elapsed >= end {
            return frames.count - 1
        }
        var remaining = elapsed.truncatingRemainder(dividingBy: total)
        for (index, frame) in frames.enumerated() {
            if remaining < frame.delay {
                return index
            }
            remaining -= frame.delay
        }
        return frames.count - 1
    }
}

/// Decodes a received `image/gif` for the conversation screen (MSGR-5.15-IOS), from bytes the
/// `ConversationAttachmentAccess` seam decrypted out of the local encrypted store — never the network.
///
/// Invariants:
/// - Only real GIF bytes decode: the `GIF87a` / `GIF89a` signature AND ImageIO's `com.compuserve.gif` type AND every
///   frame (up to `maxFrames`) decoding. Anything else is nil, which the screen turns into the generic file row — a
///   malformed GIF never reaches the animated component and never traps.
/// - The bytes are a peer's, so memory is bounded BEFORE any frame is decoded: a declared canvas edge above
///   `GIFDecodeBudget.maxCanvasEdge` is refused, at most `maxFrames` are kept, and the frames are decoded at the long
///   edge `GIFDecodeBudget.longEdge` picks (at most `maxPixel`) so all of them fit `maxDecodedBytes`. The decoded
///   bitmaps are summed as they come, and a GIF whose frames exceed the budget anyway is refused (nil).
/// - A cancelled task stops decoding between frames and yields nil.
/// - A delay under 20 ms plays as 100 ms, as browsers play it, so a zero-delay GIF does not spin.
/// - ImageIO only (no UIKit): builds and tests on macOS.
public enum GIFFrameDecoder {
    /// The most frames kept from one GIF.
    public static let maxFrames = GIFDecodeBudget.maxFrames
    /// The longest edge frames are decoded at (smaller when the budget needs it).
    public static let maxPixel = 1024
    /// The most bytes all decoded frames of one GIF may take together.
    public static let maxDecodedBytes = GIFDecodeBudget.maxDecodedBytes
    /// Delays below this many seconds play as `defaultDelay`.
    public static let minimumDelay = 0.02
    public static let defaultDelay = 0.1

    private static let magics = [Data("GIF87a".utf8), Data("GIF89a".utf8)]

    public static func decode(_ data: Data) -> GIFAnimation? {
        guard magics.contains(where: { data.starts(with: $0) }),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) as String? == UTType.gif.identifier
        else { return nil }
        let count = min(CGImageSourceGetCount(source), maxFrames)
        guard count > 0,
              let first = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = first[kCGImagePropertyPixelWidth] as? Int,
              let height = first[kCGImagePropertyPixelHeight] as? Int,
              let edge = GIFDecodeBudget.longEdge(
                  width: width,
                  height: height,
                  frames: count,
                  maxPixel: maxPixel,
                  budget: maxDecodedBytes
              )
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: edge,
        ]
        var frames: [GIFAnimation.Frame] = []
        frames.reserveCapacity(count)
        var decodedBytes = 0
        for index in 0 ..< count {
            guard !Task.isCancelled,
                  let image = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary)
            else { return nil }
            decodedBytes += image.bytesPerRow * image.height
            guard decodedBytes <= maxDecodedBytes else { return nil }
            frames.append(GIFAnimation.Frame(image: image, delay: delay(source, at: index)))
        }
        let container = CGImageSourceCopyProperties(source, nil) as? [CFString: Any]
        let gif = container?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        return GIFAnimation(frames: frames, loopCount: gif?[kCGImagePropertyGIFLoopCount] as? Int)
    }

    private static func delay(_ source: CGImageSource, at index: Int) -> Double {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        let gif = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        let stated = (gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double)
            ?? (gif?[kCGImagePropertyGIFDelayTime] as? Double)
            ?? 0
        return stated < minimumDelay ? defaultDelay : stated
    }
}
