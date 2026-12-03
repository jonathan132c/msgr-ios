import MsgrDesign
import SwiftUI
import XCTest

/// MSGR-27.13-IOS: the accent fade is monochrome — white to grey in dark, graphite to black in light — so a fill can no
/// longer be found as the saturated pixels, and text in the theme's `text` colour lies on (or next to) the fade's own
/// tones. A fill is found instead as the connected area of the theme's fade tones that holds at least one SOLID seed: a
/// pixel whose whole `solidReach`-point square lies on the fade and which reads nearer the fade's start tone than its
/// end tone (the top-leading half of a 135° fade). No text stroke is that thick, and light-theme text, the fade's end
/// tone, never seeds. One pixel of antialiased edge around the area (anything that differs from the theme background)
/// counts as the fill's, so the measured bounds keep the shape's edge.
extension AccentRender {
    /// Half the seed square's side, in points: thicker than any text stroke, thin enough for the smallest seal.
    static let solidReach: CGFloat = 1.75

    /// The bounds (points) of the solid fill of `start` → `end` (the accent fade by default) in `region`, or nil.
    /// `edge`: how far a pixel must differ from the theme background to count as the fill's antialiased edge.
    func accentFillBounds(
        in region: CGRect,
        from start: Color = MsgrColor.accent1,
        to end: Color = MsgrColor.accent2,
        edge: Double = 0.08
    ) throws -> CGRect? {
        let left = max(0, Int(region.minX * scale))
        let top = max(0, Int(region.minY * scale))
        let width = min(bitmap.pixelsWide, Int(region.maxX * scale)) - left
        let height = min(bitmap.pixelsHigh, Int(region.maxY * scale)) - top
        guard width > 0, height > 0 else { return nil }
        let masks = try FadeMasks(
            self, left: left, top: top, width: width, height: height, from: start, to: end, edge: edge
        )
        let (onFade, filled) = (masks.onFade, masks.filled)
        let solid = Self.solidSquares(onFade, width: width, height: height, reach: Int(Self.solidReach * scale))
        var queue = (0 ..< width * height).filter { solid[$0] && masks.startHalf[$0] }
        guard !queue.isEmpty else { return nil }
        var seen = [Bool](repeating: false, count: width * height)
        for pixel in queue {
            seen[pixel] = true
        }
        var (minX, minY, maxX, maxY) = (Int.max, Int.max, Int.min, Int.min)
        func include(_ x: Int, _ y: Int) {
            (minX, minY, maxX, maxY) = (min(minX, x), min(minY, y), max(maxX, x), max(maxY, y))
        }
        var index = 0
        while index < queue.count {
            let pixel = queue[index]
            index += 1
            let (x, y) = (pixel % width, pixel / width)
            include(x, y)
            for (nx, ny) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)] {
                guard nx >= 0, ny >= 0, nx < width, ny < height else { continue }
                let next = ny * width + nx
                if onFade[next] {
                    if !seen[next] {
                        seen[next] = true
                        queue.append(next)
                    }
                } else if filled[next] {
                    include(nx, ny)
                }
            }
        }
        return CGRect(
            x: CGFloat(left + minX) / scale, y: CGFloat(top + minY) / scale,
            width: CGFloat(maxX - minX + 1) / scale, height: CGFloat(maxY - minY + 1) / scale
        )
    }

    /// For each pixel, whether the whole square `reach` pixels around it is set in `mask` (a summed-area table).
    private static func solidSquares(_ mask: [Bool], width: Int, height: Int, reach: Int) -> [Bool] {
        var sums = [Int](repeating: 0, count: (width + 1) * (height + 1))
        for y in 0 ..< height {
            for x in 0 ..< width {
                sums[(y + 1) * (width + 1) + x + 1] = (mask[y * width + x] ? 1 : 0)
                    + sums[y * (width + 1) + x + 1] + sums[(y + 1) * (width + 1) + x] - sums[y * (width + 1) + x]
            }
        }
        let side = 2 * reach + 1
        var solid = [Bool](repeating: false, count: width * height)
        for y in reach ..< max(reach, height - reach) {
            for x in reach ..< max(reach, width - reach) {
                let (x0, y0, x1, y1) = (x - reach, y - reach, x + reach + 1, y + reach + 1)
                let count = sums[y1 * (width + 1) + x1] - sums[y0 * (width + 1) + x1] - sums[y1 * (width + 1) + x0]
                    + sums[y0 * (width + 1) + x0]
                solid[y * width + x] = count == side * side
            }
        }
        return solid
    }

    /// The pixel in `region` farthest from `reference`: the core of the ink drawn on a fill (or on the background) of
    /// that colour, whichever way the theme runs — dark ink on the dark theme's light fade, light ink on the light
    /// theme's dark one.
    func farthest(in region: CGRect, from reference: SampledColor) -> SampledColor? {
        samples(in: region).max { $0.distance(to: reference) < $1.distance(to: reference) }
    }

    /// `farthest(in:from:)` the midpoint of `start` → `end` as this pipeline draws them.
    func ink(in region: CGRect, on start: Color, _ end: Color) throws -> SampledColor? {
        let mid = try AccentRender.swatch(start, scheme).mixed(with: AccentRender.swatch(end, scheme), share: 0.5)
        return farthest(in: region, from: mid)
    }
}

/// Per pixel of a render's region: on the fade `start` → `end`, nearer its start tone, and off the theme background.
@MainActor
private struct FadeMasks {
    var onFade: [Bool]
    var startHalf: [Bool]
    var filled: [Bool]

    init(
        _ render: AccentRender, left: Int, top: Int, width: Int, height: Int, from start: Color, to end: Color,
        edge: Double
    ) throws {
        let first = try AccentRender.swatch(start, render.scheme)
        let last = try AccentRender.swatch(end, render.scheme)
        let ground = try AccentRender.swatch(MsgrColor.background, render.scheme)
        onFade = [Bool](repeating: false, count: width * height)
        startHalf = onFade
        filled = onFade
        for y in 0 ..< height {
            for x in 0 ..< width {
                guard let color = render.bitmap.colorAt(x: left + x, y: top + y)?.usingColorSpace(.sRGB) else {
                    continue
                }
                let sample = SampledColor(
                    red: Double(color.redComponent), green: Double(color.greenComponent),
                    blue: Double(color.blueComponent)
                )
                onFade[y * width + x] = sample.distance(toSegmentFrom: first, to: last) < AccentRender.tolerance
                startHalf[y * width + x] = sample.distance(to: first) < sample.distance(to: last)
                filled[y * width + x] = sample.distance(to: ground) > edge
            }
        }
    }
}

extension SampledColor {
    /// The largest per-channel difference to the nearest point of the sRGB segment `start` → `end`.
    func distance(toSegmentFrom start: SampledColor, to end: SampledColor) -> Double {
        let axis = [end.red - start.red, end.green - start.green, end.blue - start.blue]
        let offset = [red - start.red, green - start.green, blue - start.blue]
        let length = axis.map { $0 * $0 }.reduce(0, +)
        let share = length == 0 ? 0 : min(1, max(0, zip(axis, offset).map { $0 * $1 }.reduce(0, +) / length))
        return distance(to: start.mixed(with: end, share: share))
    }
}
