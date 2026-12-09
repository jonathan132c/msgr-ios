import CoreGraphics
import Foundation
@testable import MsgrCameraFeature
import XCTest

/// MSGR-31.17-IOS, over the exact code Send flattens with (`CameraEditFlattener`): a stroke is drawn in its pen colour
/// along its path and nowhere else, at the same RELATIVE width whatever the resolution, it turns with the picture and
/// stays on its part of the picture under a crop; a stroke-only list is really flattened (never the capture's own
/// bytes), and a crop-and-rotate-only list renders exactly as before Draw.
final class CameraEditFlattenerDrawTests: XCTestCase {
    /// `--ink-purple` (#D8B4F5) as 8-bit red, green, blue: the stroke colour every case draws with.
    private static let ink = [216, 180, 245]

    private func flattened(_ edits: CameraEditList, width: Int, height: Int) throws -> CGImage {
        let source = try CameraEditFixture.encoded(width: width, height: height)
        return try CameraEditFixture.decodedAsStored(CameraEditFlattener.flatten(source, edits: edits))
    }

    private func line(_ from: CGPoint, _ to: CGPoint, width: CGFloat = 0.1) -> CameraStroke {
        CameraStroke(points: [from, to], width: width, color: .inkPurple)
    }

    /// Whether the pixel at (`x`, `y`) (origin top-left) is the purple ink, within JPEG tolerance.
    private func isInk(_ image: CGImage, x: Int, y: Int) throws -> Bool {
        let pixel = try Self.rgb(of: image, x: x, y: y)
        return zip(pixel, Self.ink).allSatisfy { abs($0 - $1) < 40 }
    }

    func testAStrokeIsDrawnInThePenColourAlongItsPath() throws {
        let edits = CameraEditList(strokes: [line(CGPoint(x: 0.1, y: 0.25), CGPoint(x: 0.9, y: 0.25))])

        let image = try flattened(edits, width: 300, height: 200)

        XCTAssertTrue(try isInk(image, x: 75, y: 50), "no ink on the stroke's path (top-left quadrant)")
        XCTAssertTrue(try isInk(image, x: 225, y: 50), "no ink on the stroke's path (top-right quadrant)")
        XCTAssertFalse(try isInk(image, x: 75, y: 150), "ink off the stroke's path")
        XCTAssertEqual(try CameraEditFixture.quadrant(of: image, x: 75, y: 150), .blue, "the picture off it changed")
        XCTAssertEqual(try CameraEditFixture.quadrant(of: image, x: 75, y: 10), .red, "the stroke is wider than drawn")
    }

    func testASinglePointStrokeIsADot() throws {
        let dot = CameraStroke(points: [CGPoint(x: 0.25, y: 0.75)], width: 0.1, color: .inkPurple)

        let image = try flattened(CameraEditList(strokes: [dot]), width: 200, height: 200)

        XCTAssertTrue(try isInk(image, x: 50, y: 150), "a tap left no dot")
        XCTAssertEqual(try CameraEditFixture.quadrant(of: image, x: 20, y: 120), .blue)
    }

    func testTheWidthScalesWithTheFullResolution() throws {
        // A vertical line down the middle, 0.2 of the short side wide: x 0.4…0.6 of the width at any resolution.
        let edits = CameraEditList(strokes: [line(CGPoint(x: 0.5, y: 0.1), CGPoint(x: 0.5, y: 0.9), width: 0.2)])

        for (width, height) in [(60, 80), (600, 800)] {
            let image = try flattened(edits, width: width, height: height)
            let row = height / 4
            XCTAssertTrue(try isInk(image, x: width * 55 / 100, y: row), "\(width)×\(height): the band is too narrow")
            XCTAssertFalse(try isInk(image, x: width * 65 / 100, y: row), "\(width)×\(height): the band is too wide")
        }
    }

    func testAStrokeTurnsWithAQuarterTurn() throws {
        // Drawn on the top-left (red) part of the 300 × 200 picture, then the picture turns: the red part and the
        // stroke on it are now top-right of the 200 × 300 output.
        var edits = CameraEditList(strokes: [line(CGPoint(x: 0.1, y: 0.15), CGPoint(x: 0.2, y: 0.15))])
        edits.rotateClockwise()

        let image = try flattened(edits, width: 300, height: 200)

        XCTAssertEqual(image.width, 200)
        XCTAssertEqual(image.height, 300)
        XCTAssertTrue(try isInk(image, x: 170, y: 45), "the stroke did not turn with the picture")
        XCTAssertFalse(try isInk(image, x: 30, y: 45), "the stroke stayed where it was before the turn")
        XCTAssertEqual(try CameraEditFixture.corners(of: image), [.blue, .red, .green, .yellow])
    }

    func testAStrokeSurvivesACropAtItsPictureLocation() throws {
        // The 400 × 300 picture cropped to Square keeps x 50…350; a stroke at x 0.25 (100 px) lands at x 50 of it.
        let edits = CameraEditList(
            crop: .square, strokes: [line(CGPoint(x: 0.25, y: 0.4), CGPoint(x: 0.25, y: 0.6))]
        )

        let image = try flattened(edits, width: 400, height: 300)

        XCTAssertEqual(image.width, 300)
        XCTAssertEqual(image.height, 300)
        XCTAssertTrue(try isInk(image, x: 50, y: 150), "the stroke moved under the crop")
        XCTAssertFalse(try isInk(image, x: 150, y: 150), "ink where the stroke was not drawn")
    }

    func testAStrokeOnlyListIsNotReturnedAsTheOriginalBytes() throws {
        let data = try CameraEditFixture.encoded(width: 300, height: 200)
        let edits = CameraEditList(strokes: [line(CGPoint(x: 0.1, y: 0.5), CGPoint(x: 0.9, y: 0.5))])

        let output = try CameraEditFlattener.flatten(data, edits: edits)

        XCTAssertNotEqual(output, data, "a drawn photo was sent as the unedited capture")
        XCTAssertTrue(try isInk(CameraEditFixture.decodedAsStored(output), x: 150, y: 100))
    }

    func testACropOnlyListIsUnchangedByTheDrawPass() throws {
        let image = try CameraEditFixture.image(width: 300, height: 200)
        let passed = try CameraEditFlattener.drawStrokes(on: image, strokes: [])
        XCTAssertTrue(passed === image, "the draw pass redrew a stroke-less list")

        let data = try CameraEditFixture.encoded(width: 300, height: 200)
        var drawnAndUndone = CameraEditList(quarterTurns: 1, crop: .square)
        drawnAndUndone.addStroke(line(CGPoint(x: 0.2, y: 0.2), CGPoint(x: 0.8, y: 0.8)))
        drawnAndUndone.undoLastStroke()
        XCTAssertEqual(
            try CameraEditFlattener.flatten(data, edits: drawnAndUndone),
            try CameraEditFlattener.flatten(data, edits: CameraEditList(quarterTurns: 1, crop: .square)),
            "an undone stroke changed the crop-and-rotate flatten"
        )
    }

    /// The 8-bit red, green and blue of `image`'s pixel at (`x`, `y`), origin top-left.
    static func rgb(of image: CGImage, x: Int, y: Int) throws -> [Int] {
        let width = image.width
        let height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        XCTAssertTrue(drawn, "could not read the picture's pixels")
        let index = (y * width + x) * 4
        return [Int(pixels[index]), Int(pixels[index + 1]), Int(pixels[index + 2])]
    }
}
