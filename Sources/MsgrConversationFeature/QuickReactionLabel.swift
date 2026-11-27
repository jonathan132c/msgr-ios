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
///
/// MSGR-11.195-IOS: that render and ink scan happen once per (emoji, magnification, display scale, Dynamic Type size),
/// never on every body run (`inkImage`, pinned by QuickReactionCacheTests).
struct QuickReactionLabel: View {
    let emoji: String
    var magnification: CGFloat = ConversationStyle.quickReactionEmojiScale

    @Environment(\.displayScale) private var displayScale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if let image = Self.image(
            emoji,
            magnification: magnification,
            displayScale: displayScale,
            dynamicTypeSize: dynamicTypeSize
        ) {
            image
        } else {
            Text(emoji).font(ConversationStyle.quickReactionBaseFont)
        }
    }

    @MainActor
    static func image(
        _ emoji: String,
        magnification: CGFloat,
        displayScale: CGFloat,
        dynamicTypeSize: DynamicTypeSize = .large
    ) -> Image? {
        inkImage(emoji, magnification: magnification, displayScale: displayScale, dynamicTypeSize: dynamicTypeSize)
            .map { Image(decorative: $0, scale: displayScale) }
    }

    /// What one render depends on. `dynamicTypeSize` stands in for the content size category the base font resolves
    /// against (`MsgrFont.scaled`, through `UIFontMetrics`), so a Dynamic Type change renders again.
    private struct CacheKey: Hashable {
        let emoji: String
        let magnification: CGFloat
        let displayScale: CGFloat
        let dynamicTypeSize: DynamicTypeSize
    }

    /// Ink-cropped renders by key. The population is tiny (six quick-reaction emoji times the few display scales and
    /// Dynamic Type sizes a process sees), so the cap only guards against unbounded growth; past it the cache restarts.
    @MainActor private static var cache: [CacheKey: CGImage] = [:]
    private static let cacheLimit = 64

    /// The emoji rendered at `displayScale * magnification` and cut to its ink, once per key (MSGR-11.195-IOS): the
    /// render and its pixel scan run on the main actor, so a repeated body run reuses the first result.
    @MainActor
    static func inkImage(
        _ emoji: String,
        magnification: CGFloat,
        displayScale: CGFloat,
        dynamicTypeSize: DynamicTypeSize
    ) -> CGImage? {
        let key = CacheKey(
            emoji: emoji,
            magnification: magnification,
            displayScale: displayScale,
            dynamicTypeSize: dynamicTypeSize
        )
        if let cached = cache[key] {
            return cached
        }
        // An emoji's ink overhangs its line box, and a render is cut to the view's bounds: the inset keeps it whole.
        let renderer = ImageRenderer(
            content: Text(emoji)
                .font(ConversationStyle.quickReactionBaseFont)
                .padding(ConversationStyle.quickReactionInkInset)
        )
        renderer.scale = displayScale * magnification
        guard let image = renderer.cgImage.map(inkCropped) else { return nil }
        if cache.count >= cacheLimit {
            cache.removeAll()
        }
        cache[key] = image
        return image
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
