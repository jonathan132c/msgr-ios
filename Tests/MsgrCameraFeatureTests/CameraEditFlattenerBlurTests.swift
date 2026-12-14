import CoreGraphics
import Foundation
import ImageIO
@testable import MsgrCameraFeature
import UniformTypeIdentifiers
import XCTest

/// MSGR-31.8-IOS AC1's pixel contract, over the exact code Send flattens with (`CameraEditFlattener`): the pixels
/// inside each blur area differ from the original, the pixels outside are unchanged, a stroke over a blur stays
/// sharp, a blur-only list is really flattened (never the capture's own bytes) and a blur-less list renders exactly as
/// before.
///
/// "Unchanged" is EXACT at the bitmap the encoder receives (`render` against `redraw`, the same context format, so a
/// colour-space conversion cannot fake a difference) and within JPEG tolerance after the encode: a 0.95-quality
/// re-encode cannot be byte-exact, and the send pipeline re-encodes once more.
///
/// The picture is a synthetic one with fine stripes where the blur lands: this suite proves the pixel pass, not
/// detection (CameraFaceDetectorTests runs Vision over a real two-face photo).
final class CameraEditFlattenerBlurTests: XCTestCase {
    private let width = 400
    private let height = 300
    private let blurs = [
        CameraBlurArea(rect: CGRect(x: 0.15, y: 0.2, width: 0.25, height: 0.3), origin: .detected),
        CameraBlurArea(rect: CGRect(x: 0.6, y: 0.4, width: 0.25, height: 0.35), origin: .drawn),
    ]

    // MARK: Pixels

    /// 8-bit RGBA of `image`, row by row from the top.
    private func pixels(_ image: CGImage) throws -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        XCTAssertTrue(drawn, "could not read the picture's pixels")
        return bytes
    }

    /// A mid-grey picture with 4 px black and white stripes inside `stripes` (rectangles with a top-left origin), or
    /// across the whole picture when `stripes` is nil.
    private func stripedImage(in stripes: [CGRect]?, width: Int? = nil, height: Int? = nil) throws -> CGImage {
        let width = width ?? self.width
        let height = height ?? self.height
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.setFillColor(gray: 0.5, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let regions = stripes ?? [CGRect(x: 0, y: 0, width: width, height: height)]
        for region in regions {
            let bottom = CGFloat(height) - region.maxY
            for column in stride(from: Int(region.minX), to: Int(region.maxX), by: 4) {
                let odd = (column / 4).isMultiple(of: 2)
                context.setFillColor(gray: odd ? 1 : 0, alpha: 1)
                let stripe = CGRect(
                    x: CGFloat(column),
                    y: bottom,
                    width: min(4, region.maxX - CGFloat(column)),
                    height: region.height
                )
                context.fill(stripe)
            }
        }
        return try XCTUnwrap(context.makeImage())
    }

    private func png(_ image: CGImage) throws -> Data {
        let output = NSMutableData()
        let destination = try XCTUnwrap(
            CGImageDestinationCreateWithData(output as CFMutableData, UTType.png.identifier as CFString, 1, nil)
        )
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return output as Data
    }

    /// How two same-size pictures differ over `region` (a top-left rectangle): the share of pixels that changed and the
    /// mean absolute channel difference.
    private func difference(
        _ first: [UInt8], _ second: [UInt8], width: Int, in region: CGRect
    ) -> (changed: Double, mean: Double) {
        var changed = 0
        var total = 0
        var sum = 0
        for y in Int(region.minY) ..< Int(region.maxY) {
            for x in Int(region.minX) ..< Int(region.maxX) {
                let index = (y * width + x) * 4
                let delta = (0 ..< 3).map { abs(Int(first[index + $0]) - Int(second[index + $0])) }
                total += 1
                sum += delta.reduce(0, +)
                if delta.contains(where: { $0 != 0 }) {
                    changed += 1
                }
            }
        }
        return (Double(changed) / Double(max(total, 1)), Double(sum) / Double(max(total * 3, 1)))
    }

    /// Whether (`x`, `y`) lies inside any of `rects` grown by `band` pixels.
    private func isNear(_ x: Int, _ y: Int, _ rects: [CGRect], band: CGFloat) -> Bool {
        rects.contains { $0.insetBy(dx: -band, dy: -band).contains(CGPoint(x: x, y: y)) }
    }

    // MARK: AC1 at the bitmap the encoder receives

    func testPixelsInsideEachAreaDifferAndPixelsOutsideAreExactlyUnchanged() throws {
        let image = try stripedImage(in: nil)
        let edits = CameraEditList(blurs: blurs)
        let rects = edits.resolvedBlurPixelRects(for: CGSize(width: width, height: height))
        XCTAssertEqual(rects.count, 2)

        let blurred = try pixels(CameraEditFlattener.render(image, edits: edits))
        let original = try pixels(CameraEditFlattener.redraw(image))

        for (index, rect) in rects.enumerated() {
            let inside = difference(original, blurred, width: width, in: rect)
            XCTAssertGreaterThanOrEqual(inside.changed, 0.5, "area \(index): too few changed (\(inside.changed))")
            XCTAssertGreaterThanOrEqual(inside.mean, 6, "area \(index): the blur barely differs (\(inside.mean))")
        }
        var outsideChanged = 0
        for y in 0 ..< height {
            for x in 0 ..< width where !rects.contains(where: { $0.contains(CGPoint(x: x, y: y)) }) {
                let index = (y * width + x) * 4
                if (0 ..< 3).contains(where: { original[index + $0] != blurred[index + $0] }) {
                    outsideChanged += 1
                }
            }
        }
        XCTAssertEqual(outsideChanged, 0, "pixels outside every blur area changed")
    }

    func testTheBlurFillsTheWholeRectangleCornersIncluded() throws {
        // The blur covers the area's whole integral rectangle (the shape the overlay outlines), so its corners change
        // as well as its centre.
        let image = try stripedImage(in: nil)
        let edits = CameraEditList(blurs: [blurs[0]])
        let rect = try XCTUnwrap(edits.resolvedBlurPixelRects(for: CGSize(width: width, height: height)).first)

        let blurred = try pixels(CameraEditFlattener.render(image, edits: edits))
        let original = try pixels(CameraEditFlattener.redraw(image))

        let corners = [
            CGRect(x: rect.minX, y: rect.minY, width: 6, height: 6),
            CGRect(x: rect.maxX - 6, y: rect.minY, width: 6, height: 6),
            CGRect(x: rect.minX, y: rect.maxY - 6, width: 6, height: 6),
            CGRect(x: rect.maxX - 6, y: rect.maxY - 6, width: 6, height: 6),
        ]
        for corner in corners {
            XCTAssertGreaterThan(
                difference(original, blurred, width: width, in: corner).changed, 0,
                "a corner of the area's rectangle was left unblurred"
            )
        }
        let centre = CGRect(x: rect.midX - 10, y: rect.midY - 10, width: 20, height: 20)
        XCTAssertGreaterThanOrEqual(difference(original, blurred, width: width, in: centre).mean, 6)
    }

    func testEveryPixelInsideEachDetectedFaceBoxDiffers() throws {
        // AC1 over the detector's own boxes: one mid-picture and one at the picture's bottom-left edge, where the
        // padded area is clamped. Every pixel inside the face box itself, not just most of the padded area, changes.
        let image = try stripedImage(in: nil)
        let faces = [
            CGRect(x: 0.3, y: 0.35, width: 0.2, height: 0.25),
            CGRect(x: 0, y: 0.82, width: 0.15, height: 0.18),
        ]
        var edits = CameraEditList()
        XCTAssertEqual(edits.addDetectedFaces(faces), 2)

        let blurred = try pixels(CameraEditFlattener.render(image, edits: edits))
        let original = try pixels(CameraEditFlattener.redraw(image))

        for (index, face) in faces.enumerated() {
            let left = (face.minX * CGFloat(width)).rounded(.up)
            let top = (face.minY * CGFloat(height)).rounded(.up)
            let right = (face.maxX * CGFloat(width)).rounded(.down)
            let bottom = (face.maxY * CGFloat(height)).rounded(.down)
            let box = CGRect(x: left, y: top, width: right - left, height: bottom - top)
            XCTAssertEqual(
                difference(original, blurred, width: width, in: box).changed, 1,
                "face \(index): pixels inside the detected face box were left unblurred"
            )
        }
    }

    func testTheBlurIsStrongNotAFewPixelsOfSoftening() throws {
        // A hard edge down the middle (white left, black right) inside a 160 × 90 area: a Gaussian whose sigma is a
        // quarter of the shorter side is still far from white / black 10 px from the edge; a 4 px one is not.
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        let image = try XCTUnwrap(context.makeImage())
        let area = CameraBlurArea(rect: CGRect(x: 0.3, y: 0.3, width: 0.4, height: 0.3), origin: .drawn)

        let blurred = try pixels(CameraEditFlattener.render(image, edits: CameraEditList(blurs: [area])))

        let row = 135 * width * 4
        XCTAssertLessThan(Int(blurred[row + 190 * 4]), 220, "10 px left of the edge is still white: the blur is weak")
        XCTAssertGreaterThan(Int(blurred[row + 210 * 4]), 35, "10 px right of the edge is still black: weak blur")
    }

    func testABlurLessListIsNotRedrawnByTheBlurPass() throws {
        let image = try stripedImage(in: nil)

        XCTAssertTrue(try CameraEditFlattener.blurFaces(on: image, areas: []) === image, "the blur pass redrew")
        let crop = CameraEditList(quarterTurns: 1, crop: .square)
        var blurredAndRemoved = crop
        blurredAndRemoved.addBlurArea(blurs[0])
        blurredAndRemoved.removeBlurArea(at: 0)
        XCTAssertEqual(
            try pixels(CameraEditFlattener.render(image, edits: blurredAndRemoved)),
            try pixels(CameraEditFlattener.render(image, edits: crop)),
            "a removed blur area changed the crop-and-rotate render"
        )
    }

    func testTheAreasAreBlurredOnTheTurnedPictureAndNowhereElse() throws {
        let image = try stripedImage(in: nil)
        var edits = CameraEditList(blurs: [blurs[1]])
        edits.rotateClockwise()
        let turnedPlain = try pixels(CameraEditFlattener.render(image, edits: CameraEditList(quarterTurns: 1)))
        let rect = try XCTUnwrap(
            edits.resolvedBlurPixelRects(for: CGSize(width: width, height: height)).first
        )

        let output = try CameraEditFlattener.render(image, edits: edits)
        let turnedBlurred = try pixels(output)

        XCTAssertEqual(output.width, height)
        XCTAssertEqual(output.height, width)
        XCTAssertLessThan(rect.maxX, CGFloat(height) + 0.5)
        XCTAssertGreaterThan(difference(turnedPlain, turnedBlurred, width: height, in: rect).mean, 6)
        let everything = CGRect(x: 0, y: 0, width: CGFloat(height), height: CGFloat(width))
        let all = difference(turnedPlain, turnedBlurred, width: height, in: everything)
        let inside = difference(turnedPlain, turnedBlurred, width: height, in: rect)
        XCTAssertEqual(
            all.mean * everything.width * everything.height, inside.mean * rect.width * rect.height,
            accuracy: 1e-6, "pixels changed outside the turned area"
        )
    }

    func testAStrokeOverABlurStaysSharp() throws {
        let image = try stripedImage(in: nil)
        let stroke = CameraStroke(
            points: [CGPoint(x: 0.1, y: 0.3), CGPoint(x: 0.5, y: 0.3)], width: 0.1, color: .inkPurple
        )
        let edits = CameraEditList(strokes: [stroke], blurs: [blurs[0]])

        let output = try pixels(CameraEditFlattener.render(image, edits: edits))

        // (80, 90) is on the stroke (y 0.3 of 300) and inside the first blur area (x 60…160, y 60…150).
        let index = (90 * width + 80) * 4
        XCTAssertEqual(Int(output[index]), 216, accuracy: 3, "the pen's red was blurred")
        XCTAssertEqual(Int(output[index + 1]), 180, accuracy: 3)
        XCTAssertEqual(Int(output[index + 2]), 245, accuracy: 3)
    }

    // MARK: AC1 at the sent JPEG

    func testTheFlattenedJPEGDiffersInsideEachAreaAndMatchesOutsideWithinTheEncodersTolerance() throws {
        let edits = CameraEditList(blurs: blurs)
        let rects = edits.resolvedBlurPixelRects(for: CGSize(width: width, height: height))
        let source = try stripedImage(in: rects)
        let data = try png(source)

        let sent = try CameraEditFlattener.flatten(data, edits: edits)

        XCTAssertNotEqual(sent, data, "a blur-only list was sent as the unedited capture")
        let before = try pixels(CameraEditFixture.decodedAsStored(data))
        let after = try pixels(CameraEditFixture.decodedAsStored(sent))
        var outsideSum = 0
        var outsideCount = 0
        var outsideMax = 0
        for y in 0 ..< height {
            for x in 0 ..< width where !isNear(x, y, rects, band: 8) {
                let index = (y * width + x) * 4
                for channel in 0 ..< 3 {
                    let delta = abs(Int(before[index + channel]) - Int(after[index + channel]))
                    outsideSum += delta
                    outsideMax = max(outsideMax, delta)
                }
                outsideCount += 3
            }
        }
        let outsideMean = Double(outsideSum) / Double(outsideCount)
        XCTAssertLessThanOrEqual(outsideMax, 12, "pixels outside the areas moved by more than the JPEG tolerance")
        XCTAssertLessThanOrEqual(outsideMean, 1.5)
        for rect in rects {
            let inside = difference(before, after, width: width, in: rect)
            XCTAssertGreaterThanOrEqual(inside.mean, 3 * max(outsideMean, 1), "an area was not blurred in the JPEG")
        }
    }

    func testABlurOnlyFlattenCarriesNoImageProperties() throws {
        let source = try stripedImage(in: nil)
        let data = try png(source)

        let sent = try CameraEditFlattener.flatten(data, edits: CameraEditList(blurs: blurs))

        let properties = try CameraEditFixture.properties(sent)
        XCTAssertNil(properties[kCGImagePropertyGPSDictionary])
        // ImageIO always reports the JPEG's structural EXIF (pixel size, colour space); never a capture date or model.
        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        XCTAssertNil(exif[kCGImagePropertyExifDateTimeOriginal])
        XCTAssertNil(properties[kCGImagePropertyTIFFDictionary])
    }
}
