import AppKit
import MsgrDesign
import SwiftUI
import XCTest

/// MSGR-27.7-IOS: one view drawn in an AppKit window in ONE appearance (the window's and the SwiftUI environment's, so
/// the adaptive tokens resolve to that variant on any host) at a fixed 2x (MSGR-27.17-IOS), read back in sRGB points
/// from the top-left corner. The accent-fade render tests and the layout tests share it.
@MainActor
struct AccentRender {
    let bitmap: NSBitmapImageRep
    let size: CGSize
    /// The appearance it was drawn in (MSGR-27.13-IOS: `accentFillBounds` matches that theme's fade tones).
    let scheme: ColorScheme

    /// The one render scale (MSGR-27.17-IOS): the window's backing scale, SwiftUI's display scale and the bitmap's.
    nonisolated static let renderScale: CGFloat = 2

    /// Draws `view` at `size` on the theme `background`, in `scheme`.
    static func draw(_ view: some View, size: CGSize, scheme: ColorScheme) throws -> AccentRender {
        // MSGR-27.17-IOS: a fixed 2x end to end, never the host screen's scale. Hosted CI (a display-less 1x VM)
        // measured the profile seal fill at 27pt against a 28pt reference (MSGR-27.13-IOS, PR #221); a window whose
        // backing scale is forced to 1 reproduces that on the dev host, so the window (`ScaledRenderWindow`), the
        // SwiftUI environment and the bitmap all use `renderScale`. ImageRenderer is not used: it leaves out
        // AppKit-backed views such as the contact profile's ScrollView.
        let scale = renderScale
        let appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        let host = NSHostingView(
            rootView: view
                .frame(width: size.width, height: size.height, alignment: .topLeading)
                .background(MsgrColor.background)
                .environment(\.colorScheme, scheme)
                .environment(\.msgrBlockScreenshots, false)
                .environment(\.displayScale, scale)
        )
        host.appearance = appearance
        let window = ScaledRenderWindow(
            contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.appearance = appearance
        defer { window.close() }
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        host.display()
        _ = try XCTUnwrap(host.bounds.isEmpty ? nil : host.bounds, "the view did not draw")
        let bitmap = try XCTUnwrap(
            NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0
            )?.retagging(with: .sRGB),
            "the 2x render bitmap could not be built"
        )
        bitmap.size = host.bounds.size
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return AccentRender(bitmap: bitmap, size: size, scheme: scheme)
    }

    /// `token` as this same pipeline draws it: a flat swatch of it, sampled at its centre. The offscreen AppKit
    /// rasterizer does not hand back a token's exact sRGB bytes (measured on the dev host: every colour reads several
    /// steps lighter), so a sampled pixel is compared with the token DRAWN, not with its hex.
    static func swatch(_ token: Color, _ scheme: ColorScheme) throws -> SampledColor {
        let size = CGSize(width: 40, height: 40)
        let render = try draw(Rectangle().fill(token), size: size, scheme: scheme)
        return try XCTUnwrap(render.rgb(at: CGPoint(x: 20, y: 20)), "the swatch did not draw")
    }

    /// The view's fitting size when offered `width` (nil: its ideal width) — its frame, and so its hit area.
    static func fittingSize(_ view: some View, width: CGFloat? = nil) -> CGSize {
        let host = NSHostingView(rootView: view.frame(width: width))
        return host.fittingSize
    }

    var scale: CGFloat {
        CGFloat(bitmap.pixelsWide) / size.width
    }

    /// The sRGB colour at `point`.
    func rgb(at point: CGPoint) -> SampledColor? {
        let x = Int(point.x * scale)
        let y = Int(point.y * scale)
        guard x >= 0, y >= 0, x < bitmap.pixelsWide, y < bitmap.pixelsHigh,
              let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return nil }
        return SampledColor(
            red: Double(color.redComponent), green: Double(color.greenComponent), blue: Double(color.blueComponent)
        )
    }

    /// The bounds (points) of every saturated pixel in `region`: a coloured fill (the warn fade), never the greys or
    /// the theme background. The monochrome accent (MSGR-27.13-IOS) is unsaturated: find it with `accentFillBounds`.
    func fillBounds(in region: CGRect, threshold: Double = 0.2) -> CGRect? {
        var minX = Int.max
        var minY = Int.max
        var maxX = Int.min
        var maxY = Int.min
        let columns = max(0, Int(region.minX * scale)) ..< min(bitmap.pixelsWide, Int(region.maxX * scale))
        let rows = max(0, Int(region.minY * scale)) ..< min(bitmap.pixelsHigh, Int(region.maxY * scale))
        for y in rows {
            for x in columns {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                let channels = [color.redComponent, color.greenComponent, color.blueComponent]
                guard let high = channels.max(), let low = channels.min(), Double(high - low) > threshold else {
                    continue
                }
                minX = min(minX, x)
                minY = min(minY, y)
                maxX = max(maxX, x)
                maxY = max(maxY, y)
            }
        }
        guard minX <= maxX else { return nil }
        return CGRect(
            x: CGFloat(minX) / scale, y: CGFloat(minY) / scale,
            width: CGFloat(maxX - minX + 1) / scale, height: CGFloat(maxY - minY + 1) / scale
        )
    }

    /// The darkest pixel (lowest luminance) in `region`: the core of a dark glyph drawn there.
    func darkest(in region: CGRect) -> SampledColor? {
        samples(in: region).min { $0.luminance < $1.luminance }
    }

    /// The most saturated pixel in `region`: the core of an accent glyph drawn on a grey surface.
    func mostSaturated(in region: CGRect) -> SampledColor? {
        samples(in: region).max { $0.saturation < $1.saturation }
    }

    /// MSGR-27.8-IOS: the brightest pixel (highest luminance) in `region`: the core of a white glyph on a dark fill.
    func brightest(in region: CGRect) -> SampledColor? {
        samples(in: region).max { $0.luminance < $1.luminance }
    }

    /// MSGR-27.8-IOS: the reddest pixel (red above both other channels by the most) in `region`: the core of a warn
    /// glyph drawn on a grey surface, never the blue accent ring beside it.
    func reddest(in region: CGRect) -> SampledColor? {
        samples(in: region).max { $0.redness < $1.redness }
    }

    func samples(in region: CGRect) -> [SampledColor] {
        stride(from: region.minY, to: region.maxY, by: 1 / scale).flatMap { y in
            stride(from: region.minX, to: region.maxX, by: 1 / scale).compactMap { x in rgb(at: CGPoint(x: x, y: y)) }
        }
    }
}

/// MSGR-27.17-IOS: a render window whose backing scale is `AccentRender.renderScale` whatever screen the host has.
/// AppKit aligns layout and rasterizes to the WINDOW's backing scale, not SwiftUI's `displayScale`: overriding this to
/// 1 on the Retina dev host reproduced the display-less CI VM's profile seal fill exactly (x 322.5, w 26, h 27 against
/// a 28pt reference), and pinning it to 2 draws the same pixels on both.
final class ScaledRenderWindow: NSWindow {
    override var backingScaleFactor: CGFloat {
        AccentRender.renderScale
    }
}

/// The assertions the accent render and layout suites share.
extension AccentRender {
    /// Per-channel tolerance on a sampled fill or glyph core: colour conversion and antialiasing, ~15/255.
    static let tolerance = 0.06
    /// Points of slack on a measured frame (pixel rounding of the drawn edge).
    static let slack: CGFloat = 1

    /// `sample` is `token` as this pipeline draws it, within `tolerance`.
    static func assertSample(
        _ sample: SampledColor?,
        is token: Color,
        _ scheme: ColorScheme,
        _ what: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let sample = try XCTUnwrap(sample, "\(what): nothing drawn", file: file, line: line)
        let expected = try swatch(token, scheme)
        XCTAssertLessThan(
            sample.distance(to: expected), tolerance,
            "\(what) in \(scheme): \(sample), want \(expected) (the token \(SampledColor(token, scheme)) as drawn)",
            file: file, line: line
        )
    }

    /// `actual` equals `expected` within `slack` on every edge.
    static func assertRect(
        _ actual: CGRect,
        _ expected: CGRect,
        _ what: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(actual.minX, expected.minX, accuracy: slack, "\(what) x: \(actual)", file: file, line: line)
        XCTAssertEqual(actual.minY, expected.minY, accuracy: slack, "\(what) y: \(actual)", file: file, line: line)
        XCTAssertEqual(
            actual.width,
            expected.width,
            accuracy: slack,
            "\(what) width: \(actual)",
            file: file,
            line: line
        )
        XCTAssertEqual(
            actual.height, expected.height, accuracy: slack, "\(what) height: \(actual)", file: file, line: line
        )
    }
}

/// An sRGB colour, 0 … 1 per channel.
struct SampledColor: CustomStringConvertible {
    let red: Double
    let green: Double
    let blue: Double

    init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    /// A token's resolved colour in `scheme`.
    init(_ token: Color, _ scheme: ColorScheme) {
        let resolved = token.resolve(in: MsgrAppearance.environment(scheme))
        self.init(red: Double(resolved.red), green: Double(resolved.green), blue: Double(resolved.blue))
    }

    var luminance: Double {
        0.2126 * red + 0.7152 * green + 0.0722 * blue
    }

    var saturation: Double {
        max(red, green, blue) - min(red, green, blue)
    }

    var redness: Double {
        red - max(green, blue)
    }

    /// The largest per-channel difference to `other`.
    func distance(to other: SampledColor) -> Double {
        max(abs(red - other.red), abs(green - other.green), abs(blue - other.blue))
    }

    /// `share` (0 … 1) of the way to `other`, per sRGB channel.
    func mixed(with other: SampledColor, share: Double) -> SampledColor {
        SampledColor(
            red: red + (other.red - red) * share,
            green: green + (other.green - green) * share,
            blue: blue + (other.blue - blue) * share
        )
    }

    var description: String {
        let bytes = [red, green, blue].map { Int(($0 * 255).rounded()) }
        return String(format: "#%02X%02X%02X", bytes[0], bytes[1], bytes[2])
    }
}
