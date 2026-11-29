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
    private static let sharedCache = QuickReactionRasterCache(capacity: 24)

    @Environment(\.displayScale) private var displayScale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private let emoji: String
    private let magnification: CGFloat
    private let cache: QuickReactionRasterCache
    private let render: @MainActor (QuickReactionRasterKey) -> CGImage?

    init(
        emoji: String,
        magnification: CGFloat = ConversationStyle.quickReactionEmojiScale,
        cache: QuickReactionRasterCache = QuickReactionLabel.sharedCache,
        render: @escaping @MainActor (QuickReactionRasterKey) -> CGImage? = QuickReactionLabel.renderRaster
    ) {
        self.emoji = emoji
        self.magnification = magnification
        self.cache = cache
        self.render = render
    }

    var body: some View {
        let key = QuickReactionRasterKey(
            emoji: emoji,
            magnification: magnification,
            displayScale: displayScale,
            dynamicTypeSize: dynamicTypeSize
        )
        if let raster = cache.raster(for: key, render: render) {
            Image(decorative: raster, scale: displayScale)
        } else {
            Text(emoji).font(ConversationStyle.quickReactionBaseFont(for: dynamicTypeSize))
        }
    }

    @MainActor
    static func renderRaster(for key: QuickReactionRasterKey) -> CGImage? {
        // An emoji's ink overhangs its line box, and a render is cut to the view's bounds: the inset keeps it whole.
        let renderer = ImageRenderer(
            content: Text(key.emoji)
                .font(ConversationStyle.quickReactionBaseFont(for: key.dynamicTypeSize))
                .padding(ConversationStyle.quickReactionInkInset)
                .environment(\.dynamicTypeSize, key.dynamicTypeSize)
        )
        renderer.scale = key.displayScale * key.magnification
        return renderer.cgImage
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

struct QuickReactionRasterKey: Hashable {
    let emoji: String
    let magnification: CGFloat
    let displayScale: CGFloat
    let dynamicTypeSize: DynamicTypeSize
}

@MainActor
final class QuickReactionRasterCache {
    private let capacity: Int
    private var rasters: [QuickReactionRasterKey: CGImage] = [:]
    private var insertionOrder: [QuickReactionRasterKey] = []

    init(capacity: Int) {
        precondition(capacity > 0, "The raster cache needs at least one entry")
        self.capacity = capacity
    }

    func raster(for key: QuickReactionRasterKey, render: @MainActor (QuickReactionRasterKey) -> CGImage?) -> CGImage? {
        if let raster = rasters[key] {
            return raster
        }
        guard let image = render(key) else {
            return nil
        }

        let raster = QuickReactionLabel.inkCropped(image)
        if insertionOrder.count == capacity {
            rasters.removeValue(forKey: insertionOrder.removeFirst())
        }
        insertionOrder.append(key)
        rasters[key] = raster
        return raster
    }
}
