import CoreGraphics
@testable import MsgrCameraFeature
import XCTest

/// MSGR-31.17-IOS AC1, over THE edit list: three strokes and one Undo leave the first two, in order; Undo on an empty
/// list does nothing; a stroke makes the list edited and undoing every stroke makes it unedited again; strokes turn
/// with the picture; a stroke's width is a share of the short side; and a point on a cropped preview maps back onto
/// the picture where it was drawn.
final class CameraEditListDrawTests: XCTestCase {
    private func stroke(_ x: CGFloat, _ color: CameraPenColor) -> CameraStroke {
        CameraStroke(points: [CGPoint(x: x, y: 0.2), CGPoint(x: x, y: 0.8)], width: 0.05, color: color)
    }

    func testThreeStrokesAndOneUndoLeaveTheFirstTwo() {
        let first = stroke(0.1, .white)
        let second = stroke(0.5, .inkBlue)
        let third = stroke(0.9, .inkPurple)
        var list = CameraEditList()
        list.addStroke(first)
        list.addStroke(second)
        list.addStroke(third)

        list.undoLastStroke()

        XCTAssertEqual(list.strokes.count, 2, "three strokes and one Undo did not leave two")
        XCTAssertEqual(list.strokes, [first, second], "Undo did not remove the LAST stroke")
    }

    func testUndoOnAnEmptyListIsANoOp() {
        var list = CameraEditList(quarterTurns: 1, crop: .square)

        list.undoLastStroke()

        XCTAssertEqual(list, CameraEditList(quarterTurns: 1, crop: .square))
    }

    func testUndoingEveryStrokeReturnsToIdentity() {
        var list = CameraEditList()
        list.addStroke(stroke(0.3, .warn1))
        list.addStroke(stroke(0.6, .tintGreen))
        XCTAssertFalse(list.isIdentity)

        list.undoLastStroke()
        list.undoLastStroke()

        XCTAssertTrue(list.isIdentity, "a list whose strokes were all undone still reads edited")
    }

    func testAStrokeMakesTheListEdited() {
        var list = CameraEditList()
        list.addStroke(stroke(0.5, .white))

        XCTAssertFalse(list.isIdentity, "a stroke-only list would be sent as the unedited capture")
    }

    func testAStrokeWithNoPointIsDroppedAndPointsAreClamped() {
        var list = CameraEditList()
        list.addStroke(CameraStroke(points: [], width: 0.1, color: .white))
        XCTAssertEqual(list.strokes, [])

        list.addStroke(CameraStroke(points: [CGPoint(x: -1, y: 2)], width: 0.1, color: .white))
        XCTAssertEqual(list.strokes.first?.points, [CGPoint(x: 0, y: 1)])
    }

    func testStrokesTurnWithThePicture() throws {
        var list = CameraEditList()
        list.addStroke(CameraStroke(points: [CGPoint(x: 0.1, y: 0.2)], width: 0.05, color: .white))

        list.rotateClockwise()

        // The top-left area of the picture lands in its top-right after a clockwise turn: (x, y) → (1 − y, x).
        let turned = try XCTUnwrap(list.strokes.first?.points.first)
        XCTAssertEqual(turned.x, 0.8, accuracy: 1e-9)
        XCTAssertEqual(turned.y, 0.1, accuracy: 1e-9)
        for _ in 0 ..< 3 {
            list.rotateClockwise()
        }
        let back = try XCTUnwrap(list.strokes.first?.points.first)
        XCTAssertEqual(back.x, 0.1, accuracy: 1e-9, "four turns moved the stroke")
        XCTAssertEqual(back.y, 0.2, accuracy: 1e-9)
    }

    func testAStrokeWidthIsAFractionOfTheShortSideAndSurvivesATurn() {
        let list = CameraEditList()
        let pixels = CGSize(width: 300, height: 400)
        // The 300 × 400 picture drawn 150 × 200 pt: 8 pt on screen are 16 px, a share of 16 / 300 of the short side.
        let fitted = CGRect(x: 10, y: 20, width: 150, height: 200)

        let fraction = list.strokeWidthFraction(8, fitted: fitted, pixelSize: pixels)

        XCTAssertEqual(fraction, 16.0 / 300.0, accuracy: 1e-9)
        XCTAssertEqual(list.viewLineWidth(fraction, fitted: fitted, pixelSize: pixels), 8, accuracy: 1e-9)
        var turned = list
        turned.addStroke(CameraStroke(points: [CGPoint(x: 0.5, y: 0.5)], width: fraction, color: .white))
        turned.rotateClockwise()
        XCTAssertEqual(turned.strokes.first?.width, fraction, "a turn changed the stroke's width")
    }

    func testAViewPointOnACroppedPreviewMapsBackToThePicture() {
        // A 400 × 300 picture cropped to Square shows its centre 300 × 300 (x 50…350) in a 150 × 150 pt frame.
        let list = CameraEditList(crop: .square)
        let pixels = CGSize(width: 400, height: 300)
        let fitted = CGRect(x: 0, y: 100, width: 150, height: 150)

        let topLeft = list.unitPoint(fromView: CGPoint(x: 0, y: 100), fitted: fitted, pixelSize: pixels)
        let centre = list.unitPoint(fromView: CGPoint(x: 75, y: 175), fitted: fitted, pixelSize: pixels)

        XCTAssertEqual(topLeft.x, 50.0 / 400.0, accuracy: 1e-9, "the crop's left edge did not map to x = 50 px")
        XCTAssertEqual(topLeft.y, 0, accuracy: 1e-9)
        XCTAssertEqual(centre.x, 0.5, accuracy: 1e-9)
        XCTAssertEqual(centre.y, 0.5, accuracy: 1e-9)
        let back = list.viewPoint(fromUnit: topLeft, fitted: fitted, pixelSize: pixels)
        XCTAssertEqual(back.x, 0, accuracy: 1e-9)
        XCTAssertEqual(back.y, 100, accuracy: 1e-9)
    }
}
