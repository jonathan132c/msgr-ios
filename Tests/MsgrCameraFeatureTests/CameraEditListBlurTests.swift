import CoreGraphics
import Foundation
@testable import MsgrCameraFeature
import XCTest

/// MSGR-31.8-IOS, the edit list's side of Blur faces: a blur area is an entry of THE list in unit coordinates of the
/// rotated picture; a drag adds one (crop and turn honoured), a tap finds the topmost one and removes only it, the
/// list turns them with the picture, clamps them, and a blur-only list is an edit (never the capture's own bytes).
final class CameraEditListBlurTests: XCTestCase {
    /// A 300 × 200 capture shown at 300 × 200 pt: a point is a pixel.
    private let pixels = CGSize(width: 300, height: 200)
    private let fitted = CGRect(x: 0, y: 0, width: 300, height: 200)

    private func area(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CameraBlurArea {
        CameraBlurArea(rect: CGRect(x: x, y: y, width: width, height: height), origin: .drawn)
    }

    // MARK: Entries

    func testABlurOnlyListIsAnEditNotTheIdentity() {
        var list = CameraEditList()
        XCTAssertTrue(list.isIdentity)

        list.addBlurArea(area(0.1, 0.1, 0.3, 0.3))

        XCTAssertFalse(list.isIdentity, "a blur-only list would send the unblurred original bytes")
        XCTAssertEqual(list.blurs.count, 1)
        XCTAssertFalse(list.hasGeometryEdits, "a blur area is not a geometry edit")
    }

    func testAnAreaIsClampedInsideThePictureAndATinyOneIsDropped() {
        var list = CameraEditList()

        list.addBlurArea(area(-0.2, 0.8, 0.5, 0.5))
        list.addBlurArea(area(0.4, 0.4, 0.01, 0.3))

        XCTAssertEqual(list.blurs.count, 1, "the tiny area was kept")
        let rect = list.blurs[0].rect
        XCTAssertEqual(rect.minX, 0, accuracy: 1e-9)
        XCTAssertEqual(rect.minY, 0.8, accuracy: 1e-9)
        XCTAssertEqual(rect.maxX, 0.3, accuracy: 1e-9)
        XCTAssertEqual(rect.maxY, 1, accuracy: 1e-9)
        XCTAssertEqual(CameraEditList(blurs: [area(0.2, 0.2, 0.001, 0.001)]).blurs, [], "init kept a tiny area")
        XCTAssertEqual(CameraEditList(blurs: [area(0.2, 0.2, 0.4, 0.4)]).blurs.count, 1)
    }

    func testRemovingAtAnIndexRemovesOnlyThatAreaAndAnUnknownIndexNothing() {
        var list = CameraEditList(blurs: [area(0.0, 0.0, 0.2, 0.2), area(0.4, 0.4, 0.2, 0.2), area(0.7, 0.7, 0.2, 0.2)])

        list.removeBlurArea(at: 1)
        list.removeBlurArea(at: 7)
        list.removeBlurArea(at: -1)

        XCTAssertEqual(list.blurs.map(\.rect.minX), [0.0, 0.7])
    }

    func testRotatingTurnsTheAreasWithThePictureAndFourTurnsRestoreThem() {
        var list = CameraEditList(blurs: [area(0.1, 0.2, 0.3, 0.1)])

        list.rotateClockwise()

        let turned = list.blurs[0].rect
        XCTAssertEqual(turned.minX, 0.7, accuracy: 1e-9)
        XCTAssertEqual(turned.minY, 0.1, accuracy: 1e-9)
        XCTAssertEqual(turned.width, 0.1, accuracy: 1e-9)
        XCTAssertEqual(turned.height, 0.3, accuracy: 1e-9)
        for _ in 0 ..< 3 {
            list.rotateClockwise()
        }
        XCTAssertEqual(list.blurs[0].rect.minX, 0.1, accuracy: 1e-9)
        XCTAssertEqual(list.blurs[0].rect.minY, 0.2, accuracy: 1e-9)
    }

    // MARK: Detected faces

    func testDetectedFacesAreGrownAndKeepTheOriginalBoxInside() {
        var list = CameraEditList()
        let box = CGRect(x: 0.2, y: 0.3, width: 0.2, height: 0.2)

        let added = list.addDetectedFaces([box])

        XCTAssertEqual(added, 1)
        XCTAssertEqual(list.blurs[0].origin, .detected)
        XCTAssertTrue(list.blurs[0].rect.contains(box), "the padded area does not cover the detected box")
        XCTAssertEqual(list.blurs[0].rect.width, 0.2 * (1 + 2 * CameraEditList.detectedFacePadding), accuracy: 1e-9)
    }

    func testDetectedFacesAreTurnedByTheCurrentQuarterTurns() {
        var list = CameraEditList(quarterTurns: 1)

        list.addDetectedFaces([CGRect(x: 0.0, y: 0.0, width: 0.3, height: 0.1)])

        // The face is in the UPRIGHT picture's top-left corner; the picture is turned once, so it is top-right.
        let rect = list.blurs[0].rect
        XCTAssertGreaterThan(rect.minX, 0.8)
        XCTAssertLessThan(rect.minY, 0.1)
        XCTAssertGreaterThan(rect.height, rect.width, "a wide box did not turn into a tall one")
    }

    func testASmallFaceIsGrownToTheMinimumNotDropped() throws {
        var list = CameraEditList()
        let box = CGRect(x: 0.5, y: 0.5, width: 0.01, height: 0.01)

        XCTAssertEqual(list.addDetectedFaces([box]), 1, "a small face was dropped and would be sent sharp")
        let rect = try XCTUnwrap(list.blurs.first).rect
        let minimum = CameraEditList.minimumBlurFraction
        XCTAssertGreaterThanOrEqual(rect.width, minimum - 1e-9)
        XCTAssertGreaterThanOrEqual(rect.height, minimum - 1e-9)
        XCTAssertTrue(rect.contains(CGPoint(x: box.midX, y: box.midY)), "the grown area left the face")
        XCTAssertTrue(rect.contains(box), "the grown area does not cover the face")
        XCTAssertEqual(list.blurs.first?.origin, .detected)
    }

    func testASmallFaceInACornerIsShiftedInsideAtTheMinimum() {
        var list = CameraEditList()
        let minimum = CameraEditList.minimumBlurFraction

        list.addDetectedFaces([
            CGRect(x: 0, y: 0, width: 0.01, height: 0.01),
            CGRect(x: 0.99, y: 0.99, width: 0.01, height: 0.01),
        ])

        XCTAssertEqual(list.blurs.count, 2, "a face at the edge was dropped")
        guard list.blurs.count == 2 else { return }
        for area in list.blurs {
            XCTAssertEqual(area.rect.width, minimum, accuracy: 1e-9, "an edge face lost its minimum width")
            XCTAssertEqual(area.rect.height, minimum, accuracy: 1e-9, "an edge face lost its minimum height")
            XCTAssertTrue(CGRect(x: 0, y: 0, width: 1, height: 1).contains(area.rect), "outside the picture")
        }
        XCTAssertEqual(list.blurs[0].rect.minX, 0, accuracy: 1e-9)
        XCTAssertEqual(list.blurs[1].rect.maxY, 1, accuracy: 1e-9)
    }

    func testASmallFaceIsTurnedByTheCurrentQuarterTurns() throws {
        var list = CameraEditList(quarterTurns: 1)

        XCTAssertEqual(list.addDetectedFaces([CGRect(x: 0.0, y: 0.0, width: 0.02, height: 0.01)]), 1)

        // Top-left of the upright picture is top-right once turned.
        let rect = try XCTUnwrap(list.blurs.first).rect
        XCTAssertEqual(rect.maxX, 1, accuracy: 1e-9)
        XCTAssertEqual(rect.minY, 0, accuracy: 1e-9)
        XCTAssertGreaterThanOrEqual(rect.width, CameraEditList.minimumBlurFraction - 1e-9)
    }

    func testEverySmallFaceAmongLargeOnesIsCounted() {
        var list = CameraEditList()

        let added = list.addDetectedFaces([
            CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.2),
            CGRect(x: 0.5, y: 0.5, width: 0.02, height: 0.03),
            CGRect(x: 0.7, y: 0.6, width: 0.2, height: 0.2),
        ])

        XCTAssertEqual(added, 3, "the small face was not counted")
        XCTAssertEqual(list.blurs.count, 3)
    }

    func testADegenerateBoxIsNotAdded() {
        var list = CameraEditList()

        let added = list.addDetectedFaces([
            CGRect(x: 0.5, y: 0.5, width: 0, height: 0.1),
            CGRect(x: 1.5, y: 1.5, width: 0.1, height: 0.1),
            CGRect(x: CGFloat.nan, y: 0.5, width: 0.1, height: 0.1),
        ])

        XCTAssertEqual(added, 0)
        XCTAssertTrue(list.blurs.isEmpty)
    }

    // MARK: Drag, tap and pixels

    func testADragAddsADrawnAreaSpanningStartAndEnd() throws {
        let list = CameraEditList()

        let dragged = try XCTUnwrap(list.blurArea(
            from: CGPoint(x: 150, y: 100), to: CGPoint(x: 60, y: 20), fitted: fitted, pixelSize: pixels
        ))

        XCTAssertEqual(dragged.origin, .drawn)
        XCTAssertEqual(dragged.rect.minX, 0.2, accuracy: 1e-9)
        XCTAssertEqual(dragged.rect.minY, 0.1, accuracy: 1e-9)
        XCTAssertEqual(dragged.rect.width, 0.3, accuracy: 1e-9)
        XCTAssertEqual(dragged.rect.height, 0.4, accuracy: 1e-9)
    }

    func testADragSmallerThanTheMinimumAddsNothing() {
        let list = CameraEditList()

        XCTAssertNil(list.blurArea(
            from: CGPoint(x: 100, y: 100), to: CGPoint(x: 103, y: 150), fitted: fitted, pixelSize: pixels
        ))
    }

    func testADragHonoursTheCropAndTheTurn() throws {
        // Square crop of the 300 × 200 picture keeps x 50…250; the 200 × 200 preview is at x 0…200 of the view.
        let cropped = CameraEditList(crop: .square)
        let squareFit = CGRect(x: 0, y: 0, width: 200, height: 200)
        let inCrop = try XCTUnwrap(cropped.blurArea(
            from: CGPoint(x: 0, y: 0), to: CGPoint(x: 100, y: 100), fitted: squareFit, pixelSize: pixels
        ))
        XCTAssertEqual(inCrop.rect.minX, 50.0 / 300, accuracy: 1e-9, "the crop was ignored")
        XCTAssertEqual(inCrop.rect.width, 100.0 / 300, accuracy: 1e-9)

        var turned = CameraEditList()
        turned.rotateClockwise()
        let turnedFit = CGRect(x: 0, y: 0, width: 200, height: 300)
        let inTurn = try XCTUnwrap(turned.blurArea(
            from: CGPoint(x: 0, y: 0), to: CGPoint(x: 100, y: 150), fitted: turnedFit, pixelSize: pixels
        ))
        XCTAssertEqual(inTurn.rect, CGRect(x: 0, y: 0, width: 0.5, height: 0.5), "the turn was ignored")
    }

    func testATapFindsTheTopmostAreaAndAMissFindsNone() {
        let list = CameraEditList(blurs: [area(0.1, 0.1, 0.5, 0.5), area(0.3, 0.3, 0.5, 0.5)])

        // (150, 100) → unit (0.5, 0.5): inside both; the one added last is on top.
        XCTAssertEqual(list.blurAreaIndex(at: CGPoint(x: 150, y: 100), fitted: fitted, pixelSize: pixels), 1)
        XCTAssertEqual(list.blurAreaIndex(at: CGPoint(x: 45, y: 30), fitted: fitted, pixelSize: pixels), 0)
        XCTAssertNil(list.blurAreaIndex(at: CGPoint(x: 290, y: 195), fitted: fitted, pixelSize: pixels))
    }

    func testTheViewRectIsTheInverseOfTheDrag() throws {
        var list = CameraEditList(crop: .square)
        list.rotateClockwise()
        let squareFit = CGRect(x: 10, y: 20, width: 100, height: 100)
        let start = CGPoint(x: 30, y: 50)
        let end = CGPoint(x: 90, y: 100)

        let dragged = try XCTUnwrap(list.blurArea(from: start, to: end, fitted: squareFit, pixelSize: pixels))
        let drawn = list.viewRect(of: dragged, fitted: squareFit, pixelSize: pixels)

        XCTAssertEqual(drawn.minX, start.x, accuracy: 1e-6)
        XCTAssertEqual(drawn.minY, start.y, accuracy: 1e-6)
        XCTAssertEqual(drawn.maxX, end.x, accuracy: 1e-6)
        XCTAssertEqual(drawn.maxY, end.y, accuracy: 1e-6)
    }

    func testPixelRectsAreIntegralInsideTheRotatedPictureAndCoverTheUnitRect() {
        var list = CameraEditList(blurs: [area(0.333, 0.25, 0.4, 0.5), area(0.9, 0.9, 0.1, 0.1)])

        let straight = list.resolvedBlurPixelRects(for: pixels)
        XCTAssertEqual(straight[0], CGRect(x: 99, y: 50, width: 121, height: 100))
        XCTAssertEqual(straight[1], CGRect(x: 270, y: 180, width: 30, height: 20))

        list.rotateClockwise()
        let turned = list.resolvedBlurPixelRects(for: pixels)
        for rect in turned {
            XCTAssertEqual(rect, rect.integral)
            XCTAssertTrue(CGRect(x: 0, y: 0, width: 200, height: 300).contains(rect), "outside the rotated picture")
        }
    }

    func testACentredAreaSitsInTheMiddleOfTheCrop() throws {
        let list = CameraEditList(crop: .square)

        let centred = try XCTUnwrap(list.centredBlurArea(pixelSize: pixels))

        XCTAssertEqual(centred.rect.midX, 0.5, accuracy: 1e-9)
        XCTAssertEqual(centred.rect.midY, 0.5, accuracy: 1e-9)
        XCTAssertEqual(centred.origin, .drawn)
    }
}
