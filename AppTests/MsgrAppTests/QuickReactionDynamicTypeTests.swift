@testable import MsgrConversationFeature
import MsgrDesign
import SwiftUI
import UIKit
import XCTest

@MainActor
final class QuickReactionDynamicTypeTests: XCTestCase {
    func testTheCachePreservesThePreviouslyResolvedGlyphAtEachSystemSize() throws {
        let cache = QuickReactionRasterCache(capacity: 3)
        let emoji = "👍"
        var renderCount = 0

        func compare(local: DynamicTypeSize, system: UIContentSizeCategory) throws -> Data {
            let expected = try glyph(UncachedReaction(emoji: emoji), local: local, system: system)
            let label = QuickReactionLabel(emoji: emoji, cache: cache) { key in
                renderCount += 1
                return QuickReactionLabel.renderRaster(for: key)
            }
            let first = try glyph(label, local: local, system: system)
            let countAfterFirstDraw = renderCount
            let second = try glyph(label, local: local, system: system)
            XCTAssertEqual(first, expected, "First draw at \(local), \(system)")
            XCTAssertEqual(second, expected, "Cache hit at \(local), \(system)")
            XCTAssertEqual(renderCount, countAfterFirstDraw, "Repeated draw must reuse the raster")
            return expected
        }

        let standard = try compare(local: .large, system: .large)
        XCTAssertEqual(renderCount, 1)
        let localOverride = try compare(local: .accessibility5, system: .large)
        XCTAssertEqual(localOverride, standard)
        XCTAssertEqual(renderCount, 2)

        // A system trait override can resolve to the same glyph. The uncached renderer defines the expected pixels.
        _ = try compare(local: .accessibility5, system: .accessibilityMedium)
    }

    private func glyph(
        _ view: some View, local: DynamicTypeSize, system: UIContentSizeCategory
    ) throws -> Data {
        var raster: CGImage?
        UITraitCollection(preferredContentSizeCategory: system).performAsCurrent {
            let renderer = ImageRenderer(content: view
                .environment(\.dynamicTypeSize, local)
                .environment(\.displayScale, 2))
            renderer.scale = 2
            raster = renderer.cgImage
        }
        return try XCTUnwrap(UIImage(cgImage: XCTUnwrap(raster)).pngData())
    }
}

/// The pre-cache rendering path resolves its font from UIKit's current traits.
private struct UncachedReaction: View {
    let emoji: String
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        if let raster {
            Image(decorative: QuickReactionLabel.inkCropped(raster), scale: displayScale)
        }
    }

    private var raster: CGImage? {
        let font = MsgrFont.scaled(MsgrFont.bodyRegular, size: MsgrMetric.quickReactionBaseEmojiSize)
        let renderer = ImageRenderer(content: Text(emoji).font(font).padding(MsgrMetric.quickReactionInkInset))
        renderer.scale = displayScale * MsgrMetric.quickReactionEmojiScale
        return renderer.cgImage
    }
}
