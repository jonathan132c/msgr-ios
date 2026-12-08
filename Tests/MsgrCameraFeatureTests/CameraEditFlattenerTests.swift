import CoreGraphics
import Foundation
import ImageIO
@testable import MsgrCameraFeature
import UniformTypeIdentifiers
import XCTest

/// MSGR-31.16-IOS AC1, over the exact code Send flattens with (`CameraEditFlattener`): a crop to Square and one 90°
/// turn gives a square picture whose quadrants moved one corner clockwise (proven by pixel position in the bytes as
/// stored, so a turn made only by an orientation tag fails); each of Original, 4:3 and 16:9 gives that aspect ratio;
/// the full resolution is kept (the HD boundary, never the review's 2048 px decode); the EXIF orientation is baked
/// in; an unedited list sends the capture's own bytes; undecodable bytes are refused.
final class CameraEditFlattenerTests: XCTestCase {
    /// A 960 × 600 quadrant picture (1.6 : 1 — none of the presets), as a lossless PNG.
    private func source() throws -> Data {
        try CameraEditFixture.encoded(width: 960, height: 600)
    }

    private func flattened(_ edits: CameraEditList, _ data: Data? = nil) throws -> CGImage {
        let output = try CameraEditFlattener.flatten(data ?? source(), edits: edits)
        return try CameraEditFixture.decodedAsStored(output)
    }

    // MARK: Square + one 90° turn

    func testSquareAndOneTurnIsSquare() throws {
        let image = try flattened(CameraEditList(quarterTurns: 1, crop: .square))

        XCTAssertEqual(image.width, 600)
        XCTAssertEqual(image.height, 600, "the flattened picture is not square")
    }

    func testSquareAndOneTurnMovesEveryQuadrantOneCornerClockwise() throws {
        let image = try flattened(CameraEditList(quarterTurns: 1, crop: .square))

        // Source: top-left red, top-right green, bottom-right yellow, bottom-left blue. One clockwise turn puts the
        // bottom-left (blue) at the top-left. A crop that never turned would still read red there.
        XCTAssertEqual(
            try CameraEditFixture.corners(of: image), [.blue, .red, .green, .yellow],
            "the flattened picture is not turned in its pixels"
        )
    }

    func testTheFlattenedPictureCarriesNoOrientationTag() throws {
        let output = try CameraEditFlattener.flatten(source(), edits: CameraEditList(quarterTurns: 1, crop: .square))

        let orientation = try CameraEditFixture.properties(output)[kCGImagePropertyOrientation] as? Int
        XCTAssertTrue(orientation == nil || orientation == 1, "turned by an orientation tag: \(orientation ?? 0)")
    }

    // MARK: Each preset ratio

    func testOriginalKeepsThePicturesOwnAspectRatio() throws {
        let image = try flattened(CameraEditList(crop: .original))

        XCTAssertEqual(image.width, 960)
        XCTAssertEqual(image.height, 600)
    }

    /// Original through a real flatten (a half turn re-draws the picture): still the picture's own 960 × 600.
    func testOriginalWithAHalfTurnKeepsThePicturesOwnAspectRatio() throws {
        let image = try flattened(CameraEditList(quarterTurns: 2, crop: .original))

        XCTAssertEqual(image.width, 960)
        XCTAssertEqual(image.height, 600)
        XCTAssertEqual(try CameraEditFixture.corners(of: image), [.yellow, .blue, .red, .green], "not a half turn")
    }

    func testFourThreeIsFourByThree() throws {
        let image = try flattened(CameraEditList(crop: .fourThree))

        XCTAssertEqual(image.width, 800)
        XCTAssertEqual(image.height, 600)
        XCTAssertEqual(image.width * 3, image.height * 4, "not 4:3")
    }

    func testSixteenNineIsSixteenByNine() throws {
        let image = try flattened(CameraEditList(crop: .sixteenNine))

        XCTAssertEqual(image.width, 960)
        XCTAssertEqual(image.height, 540)
        XCTAssertEqual(image.width * 9, image.height * 16, "not 16:9")
    }

    func testAPresetKeepsItsLongSideAlongATurnedPicturesLongSide() throws {
        let image = try flattened(CameraEditList(quarterTurns: 1, crop: .fourThree))

        XCTAssertEqual(image.width, 600)
        XCTAssertEqual(image.height, 800, "a portrait picture's 4:3 crop is not 3 wide by 4 tall")
    }

    func testAFreeCropKeepsTheChosenRectangle() throws {
        let edits = CameraEditList(crop: .free(CGRect(x: 0, y: 0, width: 0.5, height: 0.5)))

        let image = try flattened(edits)

        XCTAssertEqual(image.width, 480)
        XCTAssertEqual(image.height, 300)
        XCTAssertEqual(try CameraEditFixture.corners(of: image), [.red, .red, .red, .red], "not the top-left quarter")
    }

    // MARK: Full resolution (HD) and orientation

    func testTheFullResolutionIsKeptNotTheReviewsDisplayDecode() throws {
        let photo = try CameraEditFixture.encoded(width: 4032, height: 3024, type: .jpeg)

        let image = try flattened(CameraEditList(quarterTurns: 1), photo)

        XCTAssertEqual(image.width, 3024)
        XCTAssertEqual(image.height, 4032, "the flatten downscaled the capture (the 2048 px display decode?)")
        XCTAssertGreaterThan(max(image.width, image.height), CameraReviewImage.maxPixelSize)
    }

    func testTheCapturesExifOrientationIsBakedInBeforeTheEdits() throws {
        // Stored 960 × 600 with orientation 6 (shown turned 90° clockwise): shown 600 × 960, blue top-left.
        let photo = try CameraEditFixture.encoded(
            width: 960, height: 600, type: .jpeg, properties: [kCGImagePropertyOrientation: 6]
        )

        let output = try CameraEditFlattener.flatten(photo, edits: CameraEditList(crop: .square))
        let image = try CameraEditFixture.decodedAsStored(output)

        XCTAssertEqual(image.width, 600)
        XCTAssertEqual(image.height, 600)
        XCTAssertEqual(try CameraEditFixture.corners(of: image), [.blue, .red, .green, .yellow])
        let orientation = try CameraEditFixture.properties(output)[kCGImagePropertyOrientation] as? Int
        XCTAssertTrue(orientation == nil || orientation == 1)
    }

    func testTheFlattenedPictureCarriesNoLocation() throws {
        let gps: [CFString: Any] = [kCGImagePropertyGPSLatitude: 52.5, kCGImagePropertyGPSLatitudeRef: "N"]
        let photo = try CameraEditFixture.encoded(
            width: 960, height: 600, type: .jpeg, properties: [kCGImagePropertyGPSDictionary: gps]
        )
        XCTAssertNotNil(try CameraEditFixture.properties(photo)[kCGImagePropertyGPSDictionary], "fixture has no GPS")

        let output = try CameraEditFlattener.flatten(photo, edits: CameraEditList(crop: .square))

        XCTAssertNil(try CameraEditFixture.properties(output)[kCGImagePropertyGPSDictionary])
    }

    // MARK: Unedited and undecodable

    func testAnUneditedListSendsTheCapturesOwnBytes() throws {
        let data = try source()

        XCTAssertEqual(try CameraEditFlattener.flatten(data, edits: CameraEditList()), data)
        var turnedBack = CameraEditList()
        for _ in 0 ..< 4 {
            turnedBack.rotateClockwise()
        }
        XCTAssertEqual(try CameraEditFlattener.flatten(data, edits: turnedBack), data, "four turns re-encoded it")
    }

    func testUndecodableBytesAreRefused() {
        XCTAssertThrowsError(
            try CameraEditFlattener.flatten(Data("capture".utf8), edits: CameraEditList(crop: .square))
        ) { error in
            XCTAssertEqual(error as? CameraEditFlattenError, .undecodable)
        }
    }

    func testTheOutputIsAJPEG() throws {
        let output = try CameraEditFlattener.flatten(source(), edits: CameraEditList(crop: .square))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(output as CFData, nil))

        XCTAssertEqual(CGImageSourceGetType(source) as String?, UTType.jpeg.identifier)
    }
}
