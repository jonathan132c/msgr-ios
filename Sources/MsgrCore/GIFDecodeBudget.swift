/// How much memory one decoded animated GIF may take (MSGR-5.15-IOS), as pure arithmetic shared by the send-side
/// `GIFSanitizer` (MsgrProtocol) and the receive-side `GIFFrameDecoder` (MsgrConversationFeature).
///
/// Invariants:
/// - A GIF's frames are decoded into bitmaps of `bytesPerPixel` bytes per pixel, so a few KB of GIF can claim
///   gigabytes (a large canvas times hundreds of tiny delta frames). The size of what is decoded is therefore chosen
///   from the DECLARED canvas and frame count before any frame is decoded, never from the compressed size.
/// - A canvas whose declared edge is empty or above `maxCanvasEdge` is refused (`longEdge` returns nil).
/// - `longEdge` is never above `maxPixel` nor the canvas's own long edge, and `frames` frames decoded at it fit within
///   `budget` bytes, row padding included (`frameBytes`); when even a 1 px long edge does not fit, it returns nil.
public enum GIFDecodeBudget {
    /// The largest declared canvas edge a GIF may have before it is refused outright.
    public static let maxCanvasEdge = 8192
    /// The most frames the conversation screen keeps from one GIF, and the most a sent GIF may carry.
    public static let maxFrames = 600
    /// The decoded-frame budget of one received GIF on the conversation screen.
    public static let maxDecodedBytes = 64 * 1_048_576
    /// The decoded-frame budget of one GIF being sanitized for sending.
    public static let maxSendDecodedBytes = 256 * 1_048_576
    /// RGBA, 8 bits per component.
    public static let bytesPerPixel = 4
    /// The row alignment the bitmap estimate rounds up to (CoreGraphics pads rows; 64 bytes covers it).
    static let rowAlignment = 64

    /// The long edge to decode a `width` x `height` canvas at, so that `frames` frames fit within `budget` bytes, at
    /// most `maxPixel` and at most the canvas's own long edge. Nil for an empty or over-`maxCanvasEdge` canvas, no
    /// frames, or a budget that not even a 1 px long edge fits.
    public static func longEdge(width: Int, height: Int, frames: Int, maxPixel: Int, budget: Int) -> Int? {
        guard width > 0, height > 0, width <= maxCanvasEdge, height <= maxCanvasEdge, frames > 0 else { return nil }
        let long = max(width, height)
        var edge = min(long, max(maxPixel, 1))
        let perFrame = budget / frames
        let fits = { (candidate: Int) in frameBytes(width: width, height: height, longEdge: candidate) <= perFrame }
        if !fits(edge) {
            // Area scales with the square of the edge: jump close to the answer, then step down past any rounding.
            let ratio = Double(perFrame) / Double(frameBytes(width: width, height: height, longEdge: edge))
            edge = min(edge, max(1, Int((Double(edge) * ratio.squareRoot()).rounded(.down))))
            while edge > 1, !fits(edge) {
                edge -= 1
            }
        }
        return fits(edge) ? edge : nil
    }

    /// An upper bound on the bytes one frame of a `width` x `height` canvas takes decoded at `longEdge`: both edges
    /// rounded UP plus one pixel, each row padded to `rowAlignment`.
    public static func frameBytes(width: Int, height: Int, longEdge: Int) -> Int {
        let long = max(width, height, 1)
        let scaledWidth = (width * longEdge + long - 1) / long + 1
        let scaledHeight = (height * longEdge + long - 1) / long + 1
        let row = (scaledWidth * bytesPerPixel + rowAlignment - 1) / rowAlignment * rowAlignment
        return row * scaledHeight
    }
}
