import MsgrDesign
import SwiftUI
import XCTest

/// MSGR-27.12-IOS: the neutral render suites' shared drawing and assertions. The neutral tones are greys a hair off the
/// theme background (light `neutral1` is within 2 % of it), so a component is drawn on the always-black story stage
/// and found as the pixels that differ from it, and every fill sample is compared with a token AS DRAWN by the same
/// pipeline (`AccentRender.swatch`) under a tolerance tighter than the gap between the two neutral tones.
@MainActor
enum NeutralRender {
    static let schemes: [ColorScheme] = [.light, .dark]
    /// Per-channel tolerance on a fill sample: well under the dark tones' ~15/255 gap.
    static let tolerance = 0.025
    /// Per-channel tolerance between two samples of one flat fill.
    static let flatTolerance = 0.01
    /// The black margin the component is drawn inside.
    static let margin: CGFloat = 12

    /// Draws `view` `margin` points inside a black stage of `size`.
    static func draw(_ view: some View, size: CGSize, scheme: ColorScheme) throws -> AccentRender {
        try AccentRender.draw(
            view.padding(margin).frame(width: size.width, height: size.height, alignment: .topLeading)
                .background(MsgrColor.storyStage),
            size: size,
            scheme: scheme
        )
    }

    /// The bounds of every pixel in `render` that differs from the black stage: the drawn component.
    static func componentBounds(_ render: AccentRender, threshold: Double = 0.04) throws -> CGRect {
        var minX = CGFloat.greatestFiniteMagnitude
        var minY = CGFloat.greatestFiniteMagnitude
        var maxX = -CGFloat.greatestFiniteMagnitude
        var maxY = -CGFloat.greatestFiniteMagnitude
        let step: CGFloat = 0.5
        for y in stride(from: 0, to: render.size.height, by: step) {
            for x in stride(from: 0, to: render.size.width, by: step) {
                guard let color = render.rgb(at: CGPoint(x: x, y: y)),
                      max(color.red, color.green, color.blue) > threshold else { continue }
                minX = min(minX, x)
                minY = min(minY, y)
                maxX = max(maxX, x + step)
                maxY = max(maxY, y + step)
            }
        }
        guard minX <= maxX else {
            throw NothingDrawn()
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// Thrown when a render holds nothing but the black stage.
    struct NothingDrawn: Error {}

    /// The two diagonal corner samples of a fill, just inside its rounded corners, and the share of the way a linear
    /// gradient from (0, 0) to (w, h) reaches at that inset.
    struct Corners {
        let topLeading: SampledColor
        let bottomTrailing: SampledColor
        let share: Double
    }

    static func corners(_ render: AccentRender, in fill: CGRect, radius: CGFloat) throws -> Corners {
        let inset = radius * (1 - 1 / 2.squareRoot()) + 1.5
        let share = Double(inset * (fill.width + fill.height) / (fill.width * fill.width + fill.height * fill.height))
        let topLeading = try XCTUnwrap(render.rgb(at: CGPoint(x: fill.minX + inset, y: fill.minY + inset)))
        let bottomTrailing = try XCTUnwrap(render.rgb(at: CGPoint(x: fill.maxX - inset, y: fill.maxY - inset)))
        return Corners(topLeading: topLeading, bottomTrailing: bottomTrailing, share: share)
    }

    /// AC1: `fill` runs from `start` at its top-leading corner to `end` at its bottom-trailing corner — each sample the
    /// gradient's colour there within `tolerance`, each nearer its own end tone, and the two clearly apart (a flat fill
    /// of any one token fails).
    static func assertFade(
        _ render: AccentRender,
        in fill: CGRect,
        radius: CGFloat,
        from start: Color = MsgrColor.neutral1,
        to end: Color = MsgrColor.neutral2,
        _ what: String,
        _ scheme: ColorScheme,
        line: UInt = #line
    ) throws {
        let first = try AccentRender.swatch(start, scheme)
        let last = try AccentRender.swatch(end, scheme)
        let sampled = try corners(render, in: fill, radius: radius)
        let (topLeading, bottomTrailing, share) = (sampled.topLeading, sampled.bottomTrailing, sampled.share)
        let label = "\(what) in \(scheme) (fill \(fill))"
        let expectedStart = first.mixed(with: last, share: share)
        let expectedEnd = first.mixed(with: last, share: 1 - share)
        XCTAssertLessThan(
            topLeading.distance(to: expectedStart), tolerance,
            "\(label): top-leading \(topLeading), want ~\(expectedStart) (start \(first))", line: line
        )
        XCTAssertLessThan(
            bottomTrailing.distance(to: expectedEnd), tolerance,
            "\(label): bottom-trailing \(bottomTrailing), want ~\(expectedEnd) (end \(last))", line: line
        )
        XCTAssertLessThan(
            topLeading.distance(to: first), topLeading.distance(to: last),
            "\(label): the top-leading corner is not the start tone's end", line: line
        )
        XCTAssertLessThan(
            bottomTrailing.distance(to: last), bottomTrailing.distance(to: first),
            "\(label): the bottom-trailing corner is not the end tone's end", line: line
        )
        XCTAssertGreaterThan(
            topLeading.distance(to: bottomTrailing), first.distance(to: last) / 2,
            "\(label): the corners \(topLeading) / \(bottomTrailing) are (nearly) one flat colour", line: line
        )
    }

    /// AC3 / AC4: `fill` (square-cornered unless `radius` says otherwise) is ONE flat `token` — both diagonal corners
    /// equal each other and the token as drawn.
    static func assertFlat(
        _ render: AccentRender,
        in fill: CGRect,
        radius: CGFloat = 0,
        is token: Color,
        _ what: String,
        _ scheme: ColorScheme,
        line: UInt = #line
    ) throws {
        let expected = try AccentRender.swatch(token, scheme)
        let sampled = try corners(render, in: fill, radius: radius)
        let (topLeading, bottomTrailing) = (sampled.topLeading, sampled.bottomTrailing)
        let label = "\(what) in \(scheme) (fill \(fill))"
        XCTAssertLessThan(
            topLeading.distance(to: bottomTrailing), flatTolerance,
            "\(label): top-leading \(topLeading) and bottom-trailing \(bottomTrailing) differ — a fade", line: line
        )
        XCTAssertLessThan(
            topLeading.distance(to: expected), flatTolerance,
            "\(label): \(topLeading), want the flat token \(expected)", line: line
        )
    }
}
