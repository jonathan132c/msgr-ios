import CoreGraphics
@testable import MsgrConversationFeature
import MsgrDesign
import SwiftUI
import XCTest

/// MSGR-5.24-IOS: the long-press menu's quick-reaction label draws each emoji at 1.5x the size the menu drew it at
/// before this change. Measured on the rendered pixels (the drawn emoji's ink box), not on a token: a label that
/// ignored its magnification would draw the base glyph and fail here. The simulator leg
/// (ConversationReactionSizeUITests) measures the system menu itself.
final class QuickReactionRenderTests: XCTestCase {
    private static let scale: CGFloat = 2
    /// One device pixel of antialiasing at each edge.
    private static let tolerance: CGFloat = 2 / scale

    func testTheMagnificationIsOneAndAHalf() {
        XCTAssertEqual(ConversationStyle.quickReactionEmojiScale, 1.5)
        XCTAssertEqual(MsgrMetric.quickReactionEmojiScale, 1.5)
    }

    @MainActor
    func testRepeatedQuickReactionRequestsRenderOnlyOnce() throws {
        let cache = QuickReactionRasterCache(capacity: 2)
        let key = reactionKey()
        let fixture = try rasterFixture()
        var renderCount = 0
        let render: @MainActor (QuickReactionRasterKey) -> CGImage? = { _ in
            renderCount += 1
            return fixture
        }

        let first = try XCTUnwrap(cache.raster(for: key, render: render))
        let second = try XCTUnwrap(cache.raster(for: key, render: render))

        XCTAssertEqual(renderCount, 1)
        XCTAssertTrue(first === second)
        XCTAssertEqual(second.width, 3)
        XCTAssertEqual(second.height, 4)
    }

    @MainActor
    func testChangingEachQuickReactionCacheKeyInputRendersAgain() throws {
        let cache = QuickReactionRasterCache(capacity: 6)
        let originalKey = reactionKey()
        let fixture = try rasterFixture()
        var renderCount = 0
        let render: @MainActor (QuickReactionRasterKey) -> CGImage? = { _ in
            renderCount += 1
            return fixture
        }
        let changedKeys = [
            reactionKey(emoji: "👍"),
            reactionKey(magnification: 1),
            reactionKey(displayScale: 3),
            reactionKey(dynamicTypeSize: .accessibility1),
            reactionKey(font: .title),
        ]

        let original = try XCTUnwrap(cache.raster(for: originalKey, render: render))
        for (index, key) in changedKeys.enumerated() {
            _ = try XCTUnwrap(cache.raster(for: key, render: render))
            XCTAssertEqual(renderCount, index + 2, "Expected a render for \(key)")
        }
        let hit = try XCTUnwrap(cache.raster(for: originalKey, render: render))

        XCTAssertTrue(hit === original)
        XCTAssertEqual(renderCount, 6)
    }

    @MainActor
    func testQuickReactionCacheEvictsTheOldestRasterAtCapacity() throws {
        let cache = QuickReactionRasterCache(capacity: 2)
        let oldestKey = reactionKey()
        let secondKey = reactionKey(emoji: "👍")
        let newestKey = reactionKey(emoji: "😂")
        let fixture = try rasterFixture()
        var renderCount = 0
        let render: @MainActor (QuickReactionRasterKey) -> CGImage? = { _ in
            renderCount += 1
            return fixture
        }

        _ = try XCTUnwrap(cache.raster(for: oldestKey, render: render))
        let second = try XCTUnwrap(cache.raster(for: secondKey, render: render))
        _ = try XCTUnwrap(cache.raster(for: oldestKey, render: render))
        _ = try XCTUnwrap(cache.raster(for: newestKey, render: render))
        let retained = try XCTUnwrap(cache.raster(for: secondKey, render: render))

        XCTAssertTrue(retained === second)
        XCTAssertEqual(renderCount, 3)
        _ = try XCTUnwrap(cache.raster(for: oldestKey, render: render))
        XCTAssertEqual(renderCount, 4)
    }

    @MainActor
    func testFailedQuickReactionRasterIsRetried() throws {
        let cache = QuickReactionRasterCache(capacity: 2)
        let key = reactionKey()
        let fixture = try rasterFixture()
        var renderCount = 0
        let render: @MainActor (QuickReactionRasterKey) -> CGImage? = { _ in
            renderCount += 1
            return renderCount == 1 ? nil : fixture
        }

        XCTAssertNil(cache.raster(for: key, render: render))
        let retry = try XCTUnwrap(cache.raster(for: key, render: render))
        let hit = try XCTUnwrap(cache.raster(for: key, render: render))

        XCTAssertTrue(hit === retry)
        XCTAssertEqual(renderCount, 2)
    }

    @MainActor
    func testQuickReactionLabelShowsBaseFontTextWhenRasterizationFails() throws {
        let emoji = "❤️"
        let baseText = Text(emoji).font(ConversationStyle.quickReactionBaseFont)
        let label = QuickReactionLabel(emoji: emoji, cache: .init(capacity: 2)) { _ in nil }

        let baseFrame = try XCTUnwrap(render(baseText))
        let fallbackFrame = try XCTUnwrap(render(label))

        XCTAssertEqual(fallbackFrame.width, baseFrame.width)
        XCTAssertEqual(fallbackFrame.height, baseFrame.height)
        XCTAssertEqual(try inkBounds(of: label), try inkBounds(of: baseText))
    }

    /// The emoji as the palette drew it before: the base face, unmagnified.
    @MainActor
    func testEachQuickReactionLabelDrawsItsEmojiAtOneAndAHalfTimesItsPreviousSize() throws {
        for emoji in ConversationPresenter.quickReactions {
            let before = try inkBounds(of: Text(emoji).font(ConversationStyle.quickReactionBaseFont))
            let after = try inkBounds(of: QuickReactionLabel(emoji: emoji))
            XCTAssertEqual(after.width, before.width * 1.5, accuracy: Self.tolerance, "\(emoji) width")
            XCTAssertEqual(after.height, before.height * 1.5, accuracy: Self.tolerance, "\(emoji) height")
        }
    }

    /// The label's own frame (what the palette lays out) is the enlarged glyph and nothing else: no transparent margin
    /// the palette's capped icon box would shrink along with the glyph.
    @MainActor
    func testTheLabelFrameIsTheEnlargedGlyph() throws {
        for emoji in ConversationPresenter.quickReactions {
            let before = try inkBounds(of: Text(emoji).font(ConversationStyle.quickReactionBaseFont))
            let frame = try XCTUnwrap(render(QuickReactionLabel(emoji: emoji)))
            let width = CGFloat(frame.width) / Self.scale
            let height = CGFloat(frame.height) / Self.scale
            XCTAssertEqual(width, before.width * 1.5, accuracy: Self.tolerance, "\(emoji) frame width")
            XCTAssertEqual(height, before.height * 1.5, accuracy: Self.tolerance, "\(emoji) frame height")
        }
    }

    /// The six quick reactions are laid out as two palette rows of three, in the presenter's order, so the system
    /// palette's evenly split cells stay wider than the 44 pt touch target (one row of six was 39 pt each).
    @MainActor
    func testTheQuickReactionsAreTwoPaletteRowsOfThreeInOrder() {
        XCTAssertEqual(MsgrMetric.quickReactionsPerPalette, 3)
        XCTAssertEqual(MessageContextMenu.quickReactionRows.map(\.count), [3, 3])
        XCTAssertEqual(MessageContextMenu.quickReactionRows.flatMap(\.self), ConversationPresenter.quickReactions)
    }

    @MainActor
    func testCroppingKeepsOnlyTheInk() throws {
        let cropped = try QuickReactionLabel.inkCropped(rasterFixture())
        XCTAssertEqual(cropped.width, 3)
        XCTAssertEqual(cropped.height, 4)
    }

    private func reactionKey(
        emoji: String = "❤️",
        magnification: CGFloat = 1.5,
        displayScale: CGFloat = 2,
        dynamicTypeSize: DynamicTypeSize = .large,
        font: Font = ConversationStyle.quickReactionBaseFont
    ) -> QuickReactionRasterKey {
        QuickReactionRasterKey(
            emoji: emoji,
            magnification: magnification,
            displayScale: displayScale,
            dynamicTypeSize: dynamicTypeSize,
            font: font
        )
    }

    private func rasterFixture() throws -> CGImage {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 10, height: 8, bitsPerComponent: 8, bytesPerRow: 40,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 2, y: 1, width: 3, height: 4))
        return try XCTUnwrap(context.makeImage())
    }

    /// The unmagnified label draws exactly the base glyph, so the comparison above has a real baseline.
    @MainActor
    func testAnUnmagnifiedLabelDrawsTheBaseGlyph() throws {
        let before = try inkBounds(of: Text("❤️").font(ConversationStyle.quickReactionBaseFont))
        let same = try inkBounds(of: QuickReactionLabel(emoji: "❤️", magnification: 1))
        XCTAssertEqual(same.width, before.width, accuracy: Self.tolerance)
        XCTAssertEqual(same.height, before.height, accuracy: Self.tolerance)
    }

    @MainActor
    private func render(_ view: some View) -> CGImage? {
        let renderer = ImageRenderer(content: view.environment(\.displayScale, Self.scale))
        renderer.scale = Self.scale
        return renderer.cgImage
    }

    /// The box, in points, of every pixel `view` draws with any opacity.
    @MainActor
    private func inkBounds(of view: some View) throws -> CGSize {
        let image = try XCTUnwrap(render(view.padding(8)), "the label did not draw")
        let width = image.width
        let height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        XCTAssertTrue(drawn)
        var minX = width, minY = height, maxX = -1, maxY = -1
        for y in 0 ..< height {
            for x in 0 ..< width where pixels[(y * width + x) * 4 + 3] > 0 {
                minX = min(minX, x)
                maxX = max(maxX, x)
                minY = min(minY, y)
                maxY = max(maxY, y)
            }
        }
        XCTAssertGreaterThanOrEqual(maxX, minX, "the label drew no ink")
        return CGSize(
            width: CGFloat(maxX - minX + 1) / Self.scale,
            height: CGFloat(maxY - minY + 1) / Self.scale
        )
    }
}
