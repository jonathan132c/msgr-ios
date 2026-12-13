import CoreGraphics
import CoreText
import Foundation
import ImageIO
import MsgrDesign
import UniformTypeIdentifiers
import XCTest

/// MSGR-31.18-IOS: what the Add text tests draw and read. The display font is not installed on the host, so it is
/// registered from App/Fonts (the TypingIndicatorClipTests pattern); pictures are read back as luma, where white text
/// on a dark picture is "ink"; and the expected glyph box of a text item is computed here, independently of the
/// production renderer, from CoreText's own glyph bounds.
enum CameraTextFixture {
    private static let fonts = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("App/Fonts", isDirectory: true)

    /// Registers Bricolage Grotesque Bold for this process; false when the display font still does not resolve.
    @discardableResult
    static func registerDisplayFont() -> Bool {
        // A second registration in the same process is refused with "already registered"; the lookup decides.
        let face = fonts.appendingPathComponent("BricolageGrotesque-Bold.ttf")
        CTFontManagerRegisterFontsForURL(face as CFURL, .process, nil)
        let font = CTFontCreateWithName(MsgrFont.displayBold as CFString, 12, nil)
        return CTFontCopyPostScriptName(font) as String == MsgrFont.displayBold
    }

    /// A solid `gray` (0…1) `width` × `height` picture encoded as `type`.
    static func solid(width: Int, height: Int, gray: CGFloat = 0, type: UTType = .jpeg) throws -> Data {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.setFillColor(red: gray, green: gray, blue: gray, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try encode(XCTUnwrap(context.makeImage()), type: type)
    }

    static func encode(_ image: CGImage, type: UTType = .jpeg) throws -> Data {
        let output = NSMutableData()
        let destination = try XCTUnwrap(
            CGImageDestinationCreateWithData(output as CFMutableData, type.identifier as CFString, 1, nil)
        )
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return output as Data
    }

    static func decode(_ data: Data) throws -> CGImage {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        return try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }

    /// Where `text`'s glyphs land (origin top-left) when drawn in `fontName` at `size` points, its typographic line box
    /// (leading excluded) centred on `center` — the placement rule the ticket's preview and flatten share.
    static func glyphBox(
        _ text: String, fontName: String = MsgrFont.displayBold, size: CGFloat, center: CGPoint
    ) -> CGRect {
        let line = line(text, fontName: fontName, size: size, ink: nil)
        let box = CTLineGetBoundsWithOptions(line, .excludeTypographicLeading)
        let glyphs = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        let originX = center.x - box.midX
        let baselineFromTop = center.y + box.midY
        return CGRect(
            x: originX + glyphs.minX, y: baselineFromTop - glyphs.maxY, width: glyphs.width, height: glyphs.height
        )
    }

    /// A reference rendering drawn here, independently of the production renderer: `text` in white on a solid black
    /// `size` picture, in `fontName` at `pointSize`, its line box centred on `center` (origin top-left).
    static func reference(
        _ text: String, fontName: String, pointSize: CGFloat, center: CGPoint, size: CGSize
    ) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(origin: .zero, size: size))
        let white = CGColor(red: 1, green: 1, blue: 1, alpha: 1)
        let line = line(text, fontName: fontName, size: pointSize, ink: white)
        let box = CTLineGetBoundsWithOptions(line, .excludeTypographicLeading)
        context.textPosition = CGPoint(x: center.x - box.midX, y: size.height - center.y - box.midY)
        CTLineDraw(line, context)
        return try XCTUnwrap(context.makeImage())
    }

    private static func line(_ text: String, fontName: String, size: CGFloat, ink: CGColor?) -> CTLine {
        var attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName(
                fontName as CFString,
                size,
                nil
            ),
        ]
        if let ink {
            attributes[NSAttributedString.Key(kCTForegroundColorAttributeName as String)] = ink
        }
        return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
    }
}

/// A picture read back as luma (0…255), origin top-left.
struct LumaMap {
    let width: Int
    let height: Int
    private let values: [UInt8]

    init(_ image: CGImage) throws {
        width = image.width
        height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        XCTAssertTrue(drawn, "could not read the picture's pixels")
        var luma = [UInt8]()
        luma.reserveCapacity(width * height)
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let red = Int(pixels[index]) * 299
            let green = Int(pixels[index + 1]) * 587
            let blue = Int(pixels[index + 2]) * 114
            let weighted = red + green + blue
            luma.append(UInt8(weighted / 1000))
        }
        values = luma
    }

    func luma(_ x: Int, _ y: Int) -> UInt8 {
        values[y * width + x]
    }

    /// The smallest rectangle holding every pixel brighter than `threshold` inside `region` (whole picture when nil).
    func inkBox(above threshold: UInt8, in region: CGRect? = nil) -> CGRect? {
        let (xs, ys) = range(region)
        var minX = Int.max, minY = Int.max, maxX = -1, maxY = -1
        for y in ys {
            for x in xs where luma(x, y) > threshold {
                minX = min(minX, x)
                minY = min(minY, y)
                maxX = max(maxX, x)
                maxY = max(maxY, y)
            }
        }
        guard maxX >= 0 else { return nil }
        return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }

    /// How many pixels inside `region` are brighter than `threshold`.
    func count(above threshold: UInt8, in region: CGRect? = nil) -> Int {
        let (xs, ys) = range(region)
        var total = 0
        for y in ys {
            for x in xs where luma(x, y) > threshold {
                total += 1
            }
        }
        return total
    }

    /// The mean absolute luma difference to `other` (same size) inside `region`.
    func meanDifference(to other: LumaMap, in region: CGRect) -> Double {
        let (xs, ys) = range(region)
        var sum = 0
        var pixels = 0
        for y in ys {
            for x in xs {
                sum += abs(Int(luma(x, y)) - Int(other.luma(x, y)))
                pixels += 1
            }
        }
        return pixels == 0 ? 0 : Double(sum) / Double(pixels)
    }

    private func range(_ region: CGRect?) -> (Range<Int>, Range<Int>) {
        let clipped = (region ?? CGRect(x: 0, y: 0, width: width, height: height))
            .intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard !clipped.isNull, !clipped.isEmpty else { return (0 ..< 0, 0 ..< 0) }
        return (
            Int(clipped.minX.rounded(.down)) ..< Int(clipped.maxX.rounded(.up)),
            Int(clipped.minY.rounded(.down)) ..< Int(clipped.maxY.rounded(.up))
        )
    }
}
