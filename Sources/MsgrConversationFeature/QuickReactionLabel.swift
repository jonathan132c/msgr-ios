import CoreGraphics
import MsgrDesign
import SwiftUI

/// One quick-reaction emoji in the long-press menu's palette (MSGR-5.24-IOS): the emoji as the palette drew it before
/// (`quickReactionBaseEmojiSize`), magnified `quickReactionEmojiScale` (1.5x) as a whole.
///
/// The system palette ignores a label's font and fits an image into a capped icon box, and an emoji glyph does not grow
/// in proportion to its point size. So the label is the base glyph rendered at 1.5x the screen's pixel density, cut to
/// the glyph's own ink (no transparent margin for the palette to shrink along with it) and shown at the screen's
/// density: the glyph the palette drew before, exactly 1.5x in every dimension.
struct QuickReactionLabel: View {
    let emoji: String
    var magnification: CGFloat = ConversationStyle.quickReactionEmojiScale

    @Environment(\.displayScale) private var displayScale

    var body: some View {
        if let image = Self.image(emoji, magnification: magnification, displayScale: displayScale) {
            image
        } else {
            Text(emoji).font(ConversationStyle.quickReactionBaseFont)
        }
    }

    @MainActor
    static func image(_ emoji: String, magnification: CGFloat, displayScale: CGFloat) -> Image? {
        // An emoji's ink overhangs its line box, and a render is cut to the view's bounds: the inset keeps it whole.
        let renderer = ImageRenderer(
            content: Text(emoji)
                .font(ConversationStyle.quickReactionBaseFont)
                .padding(ConversationStyle.quickReactionInkInset)
        )
        renderer.scale = displayScale * magnification
        return renderer.cgImage.map { Image(decorative: inkCropped($0), scale: displayScale) }
    }

    /// `image` cut to the box of its pixels with any opacity; the image itself when it has none.
    static func inkCropped(_ image: CGImage) -> CGImage {
        let width = image.width
        let height = image.height
        var alpha = [UInt8](repeating: 0, count: width * height)
        let drawn = alpha.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return image }
        var minX = width, minY = height, maxX = -1, maxY = -1
        for y in 0 ..< height {
            for x in 0 ..< width where alpha[y * width + x] > 0 {
                minX = min(minX, x)
                maxX = max(maxX, x)
                minY = min(minY, y)
                maxY = max(maxY, y)
            }
        }
        guard maxX >= minX else { return image }
        let ink = CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
        return image.cropping(to: ink) ?? image
    }
}
