import CoreGraphics
@testable import MsgrCameraFeature
import XCTest

/// MSGR-31.16-IOS AC1, the edit list's pure geometry: quarter turns wrap at four, each preset's crop has exactly that
/// aspect ratio (long side along the picture's long side), Square + one turn is square, a free crop is clamped and
/// turns with the picture, and a drag on the drawn preview maps back to the picture.
final class CameraEditListTests: XCTestCase {
    private static let landscape = CGSize(width: 960, height: 600)

    func testANewListIsUneditedOriginal() {
        let list = CameraEditList()

        XCTAssertTrue(list.isIdentity)
        XCTAssertEqual(list.quarterTurns, 0)
        XCTAssertEqual(list.crop, .original)
        XCTAssertEqual(list.outputPixelSize(for: Self.landscape), Self.landscape)
    }

    func testRotationStepsNinetyDegreesAndWrapsAfterFour() {
        var list = CameraEditList()

        list.rotateClockwise()
        XCTAssertEqual(list.quarterTurns, 1)
        XCTAssertFalse(list.isIdentity)
        XCTAssertEqual(list.rotatedSize(for: Self.landscape), CGSize(width: 600, height: 960))
        list.rotateClockwise()
        list.rotateClockwise()
        list.rotateClockwise()
        XCTAssertEqual(list.quarterTurns, 0)
        XCTAssertTrue(list.isIdentity)
        XCTAssertEqual(CameraEditList(quarterTurns: 5).quarterTurns, 1)
        XCTAssertEqual(CameraEditList(quarterTurns: -1).quarterTurns, 3)
    }

    func testSquareAndOneTurnIsSquare() {
        let size = CameraEditList(quarterTurns: 1, crop: .square).outputPixelSize(for: Self.landscape)

        XCTAssertEqual(size, CGSize(width: 600, height: 600))
    }

    func testOriginalHasThePicturesAspectRatio() {
        XCTAssertEqual(CameraEditList(crop: .original).outputPixelSize(for: Self.landscape), Self.landscape)
    }

    func testFourThreeHasThatAspectRatio() {
        let size = CameraEditList(crop: .fourThree).outputPixelSize(for: Self.landscape)

        XCTAssertEqual(size, CGSize(width: 800, height: 600))
        XCTAssertEqual(size.width / size.height, 4.0 / 3.0, accuracy: 1e-9)
    }

    func testSixteenNineHasThatAspectRatio() {
        let size = CameraEditList(crop: .sixteenNine).outputPixelSize(for: Self.landscape)

        XCTAssertEqual(size, CGSize(width: 960, height: 540))
        XCTAssertEqual(size.width / size.height, 16.0 / 9.0, accuracy: 1e-9)
    }

    func testAPresetIsCentred() {
        let rect = CameraEditList(crop: .square).resolvedCropRect(for: Self.landscape)

        XCTAssertEqual(rect, CGRect(x: 180, y: 0, width: 600, height: 600))
    }

    func testAPortraitPicturesPresetIsTallerThanWide() {
        let size = CameraEditList(crop: .sixteenNine).outputPixelSize(for: CGSize(width: 600, height: 960))

        XCTAssertEqual(size, CGSize(width: 540, height: 960))
    }

    func testThePresetsAreOriginalSquareFourThreeSixteenNine() {
        XCTAssertEqual(CameraCrop.presets, [.original, .square, .fourThree, .sixteenNine])
        XCTAssertNil(CameraCrop.original.ratio)
        XCTAssertEqual(CameraCrop.square.ratio, 1)
    }

    func testAFreeCropIsClampedInsideThePictureAndToTheMinimumSize() {
        var list = CameraEditList()

        list.setCrop(.free(CGRect(x: 0.9, y: -0.2, width: 0.5, height: 0.001)))

        guard case let .free(rect) = list.crop else { return XCTFail("not a free crop") }
        XCTAssertEqual(rect.maxX, 1, accuracy: 1e-9, "the crop left the picture")
        XCTAssertEqual(rect.minY, 0, accuracy: 1e-9)
        XCTAssertEqual(rect.height, CameraEditList.minimumFreeCropFraction, accuracy: 1e-9)
        XCTAssertFalse(list.isIdentity)
    }

    func testAFreeCropTurnsWithThePicture() {
        var list = CameraEditList(crop: .free(CGRect(x: 0, y: 0, width: 0.5, height: 0.25)))

        list.rotateClockwise()

        // The top-left strip of the picture is the top-right strip once the picture has turned clockwise.
        XCTAssertEqual(list.crop, .free(CGRect(x: 0.75, y: 0, width: 0.25, height: 0.5)))
    }

    func testAWholePictureFreeCropIsUnedited() {
        XCTAssertTrue(CameraEditList(crop: .free(CGRect(x: 0, y: 0, width: 1, height: 1))).isIdentity)
    }

    func testTheFittedRectIsCentredAndKeepsTheAspect() {
        let fitted = CameraEditList.fittedRect(
            content: CGSize(width: 960, height: 600), in: CGRect(x: 0, y: 0, width: 390, height: 500)
        )

        XCTAssertEqual(fitted.width, 390, accuracy: 1e-9)
        XCTAssertEqual(fitted.height, 243.75, accuracy: 1e-9)
        XCTAssertEqual(fitted.midY, 250, accuracy: 1e-9)
        XCTAssertEqual(CameraEditList.fittedRect(content: .zero, in: CGRect(x: 0, y: 0, width: 1, height: 1)), .zero)
    }

    func testADragOnThePreviewMapsToAFreeCrop() {
        let fitted = CGRect(x: 10, y: 20, width: 200, height: 100)

        let crop = CameraEditList.freeCrop(from: CGPoint(x: 110, y: 120), to: CGPoint(x: 0, y: 70), in: fitted)

        XCTAssertEqual(crop, .free(CGRect(x: 0, y: 0.5, width: 0.5, height: 0.5)), "not clamped and normalised")
    }
}
