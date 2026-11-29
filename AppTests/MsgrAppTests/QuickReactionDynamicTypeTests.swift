@testable import MsgrConversationFeature
import SwiftUI
import UIKit
import XCTest

@MainActor
final class QuickReactionDynamicTypeTests: XCTestCase {
    func testCachedAndFreshGlyphsHonorTheLocalTextSizeAcrossSystemSizeChanges() throws {
        let cache = QuickReactionRasterCache(capacity: 2)
        let standard = try glyph(.large, systemSize: .large, cache: cache)
        let enlarged = try glyph(.accessibility5, systemSize: .large, cache: cache)
        XCTAssertGreaterThan(enlarged.width, standard.width)

        let hit = try glyph(.accessibility5, systemSize: .accessibilityMedium, cache: cache)
        let fresh = try glyph(.accessibility5, systemSize: .accessibilityMedium, cache: .init(capacity: 1))
        let expected = try XCTUnwrap(UIImage(cgImage: enlarged).pngData())
        XCTAssertEqual(UIImage(cgImage: hit).pngData(), expected)
        XCTAssertEqual(UIImage(cgImage: fresh).pngData(), expected)
    }

    private func glyph(
        _ localSize: DynamicTypeSize, systemSize: UIContentSizeCategory, cache: QuickReactionRasterCache
    ) throws -> CGImage {
        let label = QuickReactionLabel(emoji: "👍", cache: cache) { key in
            var raster: CGImage?
            UITraitCollection(preferredContentSizeCategory: systemSize).performAsCurrent {
                raster = QuickReactionLabel.renderRaster(for: key)
            }
            return raster
        }
        let renderer = ImageRenderer(content: label
            .environment(\.dynamicTypeSize, localSize)
            .environment(\.displayScale, 2))
        renderer.scale = 2
        return try XCTUnwrap(renderer.cgImage)
    }
}
