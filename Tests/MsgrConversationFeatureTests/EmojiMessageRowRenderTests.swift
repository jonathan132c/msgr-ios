import CoreGraphics
@testable import MsgrConversationFeature
import MsgrDesign
import MsgrStorage
import SwiftUI
import XCTest

@MainActor
final class EmojiMessageRowRenderTests: XCTestCase {
    private let model = ConversationModel(
        conversationID: ConversationFixture.conversationID,
        makeStore: { () throws(MsgrStorageError) -> MessageStore in throw .databaseMissing },
        messaging: RecordingMessaging()
    )

    func testOneAndTwoEmojiDrawAtDoubleSizeWithoutFill() throws {
        let thumb = "👍🏽"
        let familyAndThumb = "👨‍👩‍👧‍👦👍🏽"
        let faceInClouds = "😶\u{200D}🌫"
        let largeThumb = try bodyReference(thumb, multiplier: 2).emojiBounds()
        let captionHeight = try Raster(Text(verbatim: "14:02").font(ConversationStyle.statusFont)).height
        for body in [thumb, familyAndThumb, faceInClouds, faceInClouds + thumb] {
            let includesFamily = body == familyAndThumb
            let reference = try bodyReference(body, multiplier: 2)
            let large = try reference.emojiBounds(includesFamily: includesFamily)
            let regular = try bodyReference(body, multiplier: 1).emojiBounds(includesFamily: includesFamily)
            XCTAssertGreaterThan(large.height, regular.height + 2)
            if includesFamily {
                XCTAssertGreaterThan(large.width, largeThumb.width + 2, "The reference must capture both glyphs")
            }
            for direction in [MessageDirection.incoming, .outgoing] {
                let image = try snapshot(row(body, direction))
                let bottom = direction == .incoming
                    ? ConversationStyle.incomingVerticalPadding : ConversationStyle.outgoingBottomPadding
                let captionTop = image.height - Int(bottom * Raster.scale) - captionHeight
                let ink = try image.emojiBounds(in: 0 ..< captionTop, includesFamily: includesFamily)
                XCTAssertEqual(ink.height, large.height, accuracy: 2, "\(direction) \(body) emoji ink height")
                XCTAssertEqual(ink.width, large.width, accuracy: 2, "\(direction) \(body) emoji ink width")
                assertNoFill(image, ink: ink, reference: reference, referenceInk: large, label: "\(direction) \(body)")
            }
        }
    }

    func testWallpaperKeepsAnOpaqueSurfaceAroundEnlargedEmoji() throws {
        model.chatBackground = Data([1])
        let surface = try backdropPixel()
        for direction in [MessageDirection.incoming, .outgoing] {
            let image = try Raster(
                MessageBubbleView(row: row("👍🏽", direction), model: model, onQuote: {})
                    .frame(width: 360).background(Color.green)
            )
            let ink = try image.emojiBounds()
            let y = Int(ink.midY)
            XCTAssertNotEqual(image.pixel(image.width / 2, y), surface)
            XCTAssertEqual(image.pixel(Int(ink.minX) - 4, y), surface)
        }
    }

    func testThreeOrMoreEmojiAndMixedTextKeepRegularBubbles() throws {
        let backdrop = try backdropPixel()
        let neutral1 = try tokenPixel(MsgrColor.neutral1)
        let neutral2 = try tokenPixel(MsgrColor.neutral2)
        for body in ["👍🏽👍🏽👍🏽", "👍🏽👍🏽👍🏽👍🏽", "👍🏽 hi", "👍\u{200D}©", "👍🇦🇦"] {
            let regular = try bodyReference(body, multiplier: 1).emojiBounds()
            for direction in [MessageDirection.incoming, .outgoing] {
                let image = try snapshot(row(body, direction))
                let ink = try image.emojiBounds()
                XCTAssertEqual(ink.height, regular.height, accuracy: 2, "\(direction) \(body) emoji ink height")

                // Compare both interior padding samples to a swatch of the same size and gradient direction. These
                // renders are light. Only the light INCOMING bubble's neutral fade starts within a few 1/255 steps of
                // the light background (MSGR-27.12-IOS): it alone is found as anything more than 2/255 off it, and
                // its leading padding must instead sit nearer `neutral1` than `neutral2`. Every other bubble keeps
                // the 5/255 stand-off at both samples.
                let y = Int(ink.midY)
                XCTAssertEqual(image.pixel(image.width / 2, y), backdrop, "\(direction) \(body) exterior")
                let lightIncoming = direction == .incoming
                let threshold = lightIncoming ? 2 : 5
                let fill = try image.bounds(in: y ..< y + 1) { $0.distance(to: backdrop) > threshold }
                let style = direction == .incoming
                    ? AnyShapeStyle(ConversationStyle.incomingFill) : AnyShapeStyle(ConversationStyle.outgoingFill)
                let swatch = try Raster(Rectangle().fill(style).frame(
                    width: fill.width / Raster.scale, height: CGFloat(image.height) / Raster.scale
                ))
                let trailing = Int(fill.width) - 7
                for offset in [6, trailing] {
                    let actual = image.pixel(Int(fill.minX) + offset, y)
                    let expected = swatch.pixel(offset, y)
                    let label = "\(direction) \(body), padding at offset \(offset)"
                    if lightIncoming, offset != trailing {
                        XCTAssertLessThan(actual.distance(to: neutral1), actual.distance(to: neutral2), label)
                    } else {
                        XCTAssertGreaterThan(actual.distance(to: backdrop), 5, label)
                    }
                    XCTAssertLessThanOrEqual(actual.distance(to: expected), 4, "\(label) \(actual) vs \(expected)")
                }
            }
        }
    }

    func testBubblelessMetadataRemainsVisible() throws {
        let light = try backdropPixel(scheme: .light)
        let dark = try backdropPixel(scheme: .dark)
        XCTAssertNotEqual(light, dark, "The light and dark renders must use different backdrops")
        try assertMetadata(row("👍🏽", .incoming, status: .read), expected: "14:02")
        let outgoing: [(MessageStatus?, String)] = [
            (nil, "14:02"), (.sent, "14:02 · Sent"), (.delivered, "14:02 · Delivered"), (.read, "14:02 · Read"),
        ]
        for (status, expected) in outgoing {
            try assertMetadata(row("👍🏽", .outgoing, status: status), expected: expected)
        }
    }

    private func assertMetadata(_ message: ConversationRow, expected: String) throws {
        XCTAssertEqual(message.caption, expected)
        let pose = MessageMotion.pose(.send, elapsed: 0.1, reduced: false)
        let entrance = try XCTUnwrap(MessageEntranceModifier.look(.send, pose: pose))
        for scheme in [ColorScheme.light, .dark] {
            let body = try bodyReference(message.text, multiplier: 2, scheme: scheme)
            let bodyInk = try body.emojiBounds()
            let reference = try Raster(
                Text(verbatim: expected).font(ConversationStyle.statusFont)
                    .foregroundStyle(ConversationStyle.incomingTime).padding(2), scheme: scheme
            )
            let expectedInk = try reference.captionProfile(below: 0)
            for look in message.kind == .outgoing ? [nil, entrance] : [nil] {
                let label = "\(message.kind) \(scheme), entrance \(look != nil), \(expected)"
                let image = try snapshot(message, scheme: scheme, entrance: look)
                let emoji = try image.emojiBounds()
                assertNoFill(image, ink: emoji, reference: body, referenceInk: bodyInk, label: label)
                let bottom = message.kind == .incoming
                    ? ConversationStyle.incomingVerticalPadding : ConversationStyle.outgoingBottomPadding
                let captionTop = image.height - Int(bottom * Raster.scale) - reference.height
                let caption = try image.captionProfile(below: captionTop)
                XCTAssertEqual(Double(caption.count), Double(expectedInk.count), accuracy: 2, label)
                let difference = zip(caption, expectedInk).reduce(0) { $0 + abs($1.0 - $1.1) }
                XCTAssertLessThanOrEqual(difference, expectedInk.reduce(0, +) / 6, label)
            }
        }
    }

    private func assertNoFill(_ image: Raster, ink: CGRect, reference: Raster, referenceInk: CGRect, label: String) {
        let backdrop = reference.pixel(0, 0)
        let dx = Int(ink.minX - referenceInk.minX)
        let dy = Int(ink.minY - referenceInk.minY)
        guard dx >= 0, dy >= 0, dx + reference.width <= image.width, dy + reference.height <= image.height else {
            return XCTFail("\(label) the padded reference falls outside the row")
        }
        // Align the padded standalone glyphs to the row. Check the exposed surface between and around the glyphs.
        for y in 1 ..< reference.height - 1 {
            for x in 1 ..< reference.width - 1 where image.pixel(x + dx, y + dy).distance(to: backdrop) > 2 {
                // Allow a pixel of antialiasing at the reference glyph's edge.
                let touchesGlyph = (y - 1 ... y + 1).contains { row in
                    (x - 1 ... x + 1).contains { reference.pixel($0, row).distance(to: backdrop) > 2 }
                }
                if !touchesGlyph {
                    XCTFail("\(label) unexpected fill at (\(x + dx), \(y + dy))")
                    return
                }
            }
        }
    }

    private func backdropPixel(scheme: ColorScheme = .light) throws -> Raster.Pixel {
        try tokenPixel(ConversationStyle.screenBackground, scheme: scheme)
    }

    private func tokenPixel(_ color: Color, scheme: ColorScheme = .light) throws -> Raster.Pixel {
        try Raster(Rectangle().fill(color).frame(width: 1, height: 1), scheme: scheme).pixel(0, 0)
    }

    private func row(_ body: String, _ direction: MessageDirection, status: MessageStatus? = nil) -> ConversationRow {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let presenter = ConversationPresenter(calendar: calendar, locale: Locale(identifier: "en_GB"))
        let message = ConversationMessage(
            id: "emoji", direction: direction, kind: .text, systemType: nil,
            timestamp: 50_520_000, body: body, status: status, quote: nil
        )
        return presenter.row(for: message, peerName: "Mara")
    }

    private func snapshot(
        _ row: ConversationRow, scheme: ColorScheme = .light, entrance: MessageEntranceLook? = nil
    ) throws -> Raster {
        try Raster(
            MessageBubbleView(row: row, model: model, onQuote: {})
                .environment(\.messageEntranceLook, entrance).frame(width: 360), scheme: scheme
        )
    }

    private func bodyReference(_ body: String, multiplier: CGFloat, scheme: ColorScheme = .light) throws -> Raster {
        let font = MsgrFont.scaled(MsgrFont.bodyRegular, size: ConversationStyle.bodySize * multiplier)
        return try Raster(Text(verbatim: body).font(font).padding(4), scheme: scheme)
    }
}

/// Samples sRGB pixels at a fixed scale. Warm skin tones distinguish emoji ink from text and either bubble fill.
private struct Raster {
    static let scale: CGFloat = 2
    typealias Pixel = SIMD3<Int>
    let width: Int
    let height: Int
    let bytes: [UInt8]

    @MainActor
    init(_ view: some View, scheme: ColorScheme = .light) throws {
        let renderer = ImageRenderer(content: view.background(ConversationStyle.screenBackground)
            .environment(\.colorScheme, scheme)
            .environment(\.displayScale, Self.scale)
            .environment(\.dynamicTypeSize, .large)
            .environment(\.layoutDirection, .leftToRight))
        renderer.scale = Self.scale
        let image = try XCTUnwrap(renderer.cgImage)
        let width = image.width, height = image.height
        self.width = width
        self.height = height
        let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let data = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        bytes = Array(UnsafeBufferPointer(start: data, count: width * height * 4))
    }

    func pixel(_ x: Int, _ y: Int) -> Pixel {
        let index = 4 * (y * width + x)
        return Pixel(Int(bytes[index]), Int(bytes[index + 1]), Int(bytes[index + 2]))
    }

    func emojiBounds(in rows: Range<Int>? = nil, includesFamily: Bool = false) throws -> CGRect {
        try bounds(in: rows ?? 0 ..< height) { pixel in
            let warmInk = pixel.x - pixel.z > 55 && pixel.x - pixel.y > 15
            // The family glyph also has darker blue ink than either end of the outgoing gradient.
            let familyInk = includesFamily && pixel.z - pixel.x > 25 && pixel.z < 205
            return warmInk || familyInk
        }
    }

    func bounds(in rows: Range<Int>, matching predicate: (Pixel) -> Bool) throws -> CGRect {
        var rect = CGRect.null
        for y in rows {
            for x in 0 ..< width where predicate(pixel(x, y)) {
                rect = rect.union(CGRect(x: x, y: y, width: 1, height: 1))
            }
        }
        return try XCTUnwrap(rect.isNull ? nil : rect, "No matching ink in rows \(rows)")
    }

    /// Each column's total ink contrast in the caption, cropped to the text. This checks the timestamp and suffix.
    func captionProfile(below y: Int) throws -> [Int] {
        let backdrop = pixel(width / 2, height - 1)
        let ink = try bounds(in: y ..< height) { $0.distance(to: backdrop) > 8 }
        return (Int(ink.minX) ..< Int(ink.maxX)).map { x in
            (Int(ink.minY) ..< Int(ink.maxY)).reduce(0) { $0 + pixel(x, $1).distance(to: backdrop) }
        }
    }
}

private extension SIMD3<Int> {
    func distance(to other: Self) -> Int {
        Swift.max(abs(x - other.x), abs(y - other.y), abs(z - other.z))
    }
}
