import CoreGraphics
@testable import MsgrCameraFeature
import MsgrDesign
import XCTest

/// MSGR-31.18-IOS: Add text's entries in the ONE edit list and their pure geometry — a blank text is refused, every
/// centre and scale is clamped, a text item is an edit (so the flattener never short-circuits past it), and the size
/// follows the picture's short side so the preview and the flatten agree at any resolution.
final class CameraEditTextTests: XCTestCase {
    func testAddedTextIsTrimmedCentredAtScaleOneWithItsOwnID() {
        var list = CameraEditList()

        let first = list.addText("  Hello \n")
        let second = list.addText("World")

        XCTAssertEqual(first, 0)
        XCTAssertEqual(second, 1)
        XCTAssertEqual(list.texts.map(\.text), ["Hello", "World"])
        XCTAssertEqual(list.texts.first?.center, CGPoint(x: 0.5, y: 0.5))
        XCTAssertEqual(list.texts.first?.scale, 1)
    }

    func testABlankTextAddsNothing() {
        var list = CameraEditList()

        XCTAssertNil(list.addText("   \n "))

        XCTAssertEqual(list.texts, [])
        XCTAssertTrue(list.isIdentity)
    }

    func testATextOnlyListIsAnEditButNotAGeometryEdit() {
        var list = CameraEditList()
        list.addText("Hi")

        XCTAssertFalse(list.isIdentity, "a list holding only text reads unedited, so the flatten would skip it")
        XCTAssertFalse(list.hasGeometryEdits)
        XCTAssertTrue(CameraEditList(quarterTurns: 1).hasGeometryEdits)
        XCTAssertTrue(CameraEditList(crop: .square).hasGeometryEdits)
    }

    func testMovesAndScalesAreClamped() throws {
        var list = CameraEditList()
        let id = try XCTUnwrap(list.addText("Hi"))

        list.moveText(id: id, to: CGPoint(x: -0.4, y: 1.7))
        list.scaleText(id: id, to: 40)
        XCTAssertEqual(list.texts.first?.center, CGPoint(x: 0, y: 1))
        XCTAssertEqual(list.texts.first?.scale, CameraTextItem.maximumScale)

        list.scaleText(id: id, to: 0.01)
        XCTAssertEqual(list.texts.first?.scale, CameraTextItem.minimumScale)
        XCTAssertEqual(CameraTextItem.minimumScale, MsgrMetric.cameraSendEditTextMinScale)
        XCTAssertEqual(CameraTextItem.maximumScale, MsgrMetric.cameraSendEditTextMaxScale)

        list.moveText(id: 99, to: CGPoint(x: 0.3, y: 0.3))
        XCTAssertEqual(list.texts.first?.center, CGPoint(x: 0, y: 1), "a move for another id changed this item")
    }

    func testListsWithDifferentTextAreNotEqual() throws {
        var moved = CameraEditList()
        let id = try XCTUnwrap(moved.addText("Hi"))
        var unmoved = CameraEditList()
        unmoved.addText("Hi")
        XCTAssertEqual(moved, unmoved)

        moved.moveText(id: id, to: CGPoint(x: 0.2, y: 0.2))

        XCTAssertNotEqual(moved, unmoved)
        XCTAssertNotEqual(Set([moved, unmoved]).count, 1)
    }

    // MARK: Layout

    func testTheSizeIsThirtyTwoPointsOnTheReferenceWidthAndFollowsTheShortSide() {
        XCTAssertEqual(MsgrMetric.cameraSendEditTextSize, 32)
        XCTAssertEqual(MsgrMetric.cameraSendEditTextReferenceWidth, 390)
        XCTAssertEqual(CameraTextLayout.fontSize(scale: 1, pictureSize: CGSize(width: 390, height: 844)), 32)
        XCTAssertEqual(CameraTextLayout.fontSize(scale: 1, pictureSize: CGSize(width: 844, height: 390)), 32)
        XCTAssertEqual(
            CameraTextLayout.fontSize(scale: 2, pictureSize: CGSize(width: 780, height: 1000)), 128, accuracy: 0.001
        )
    }

    func testTheSameItemIsTheSameShareOfAPictureAtAnyResolution() {
        let item = CameraTextItem(id: 0, text: "Hi", center: CGPoint(x: 0.25, y: 0.7), scale: 1.5)
        let small = CGSize(width: 2048, height: 1536)
        let full = CGSize(width: 4032, height: 3024)

        let ratio = full.width / small.width
        XCTAssertEqual(
            CameraTextLayout.fontSize(for: item, pictureSize: full),
            CameraTextLayout.fontSize(for: item, pictureSize: small) * ratio, accuracy: 0.001
        )
        let center = CameraTextLayout.pixelCenter(for: item, pictureSize: small)
        XCTAssertEqual(center.x, 512, accuracy: 0.001)
        XCTAssertEqual(center.y, 1075.2, accuracy: 0.001, "the centre is not measured from the top")
        XCTAssertEqual(CameraTextLayout.pixelCenter(for: item, pictureSize: full).x, 1008, accuracy: 0.001)
    }

    func testADragMovesTheCentreByItsShareOfTheDrawnPicture() {
        let fitted = CGRect(x: 0, y: 100, width: 390, height: 292.5)

        let moved = CameraTextLayout.movedCenter(
            from: CGPoint(x: 0.5, y: 0.5), translation: CGSize(width: -97.5, height: 58.5), in: fitted
        )

        XCTAssertEqual(moved.x, 0.25, accuracy: 0.0001)
        XCTAssertEqual(moved.y, 0.7, accuracy: 0.0001)
        let offPicture = CameraTextLayout.movedCenter(
            from: CGPoint(x: 0.9, y: 0.5), translation: CGSize(width: 500, height: 0), in: fitted
        )
        XCTAssertEqual(offPicture, CGPoint(x: 1, y: 0.5), "a drag off the picture left the item outside it")
        let unmeasured = CameraTextLayout.movedCenter(
            from: CGPoint(x: 0.4, y: 0.4), translation: CGSize(width: 10, height: 10), in: .zero
        )
        XCTAssertEqual(unmeasured, CGPoint(x: 0.4, y: 0.4))
    }

    func testAPinchMultipliesTheScaleWithinItsBounds() {
        XCTAssertEqual(CameraTextLayout.scaled(from: 1, magnification: 2), 2)
        XCTAssertEqual(CameraTextLayout.scaled(from: 1.5, magnification: 0.5), 0.75)
        XCTAssertEqual(CameraTextLayout.scaled(from: 3, magnification: 3), CameraTextItem.maximumScale)
        XCTAssertEqual(CameraTextLayout.scaled(from: 0.6, magnification: 0.1), CameraTextItem.minimumScale)
    }

    // MARK: VoiceOver move and resize (MSGR-11.260-IOS)

    func testANudgeMovesTheCentreByTheTokensShareAndStaysInsideThePicture() {
        XCTAssertEqual(MsgrMetric.cameraSendEditTextNudge, 0.05)
        let origin = CGPoint(x: 0.5, y: 0.5)

        let right = CameraTextLayout.nudged(origin, dx: 1, dy: 0)
        let up = CameraTextLayout.nudged(origin, dx: 0, dy: -1)

        XCTAssertEqual(right.x, 0.55, accuracy: 0.0001)
        XCTAssertEqual(right.y, 0.5, accuracy: 0.0001)
        XCTAssertEqual(up.x, 0.5, accuracy: 0.0001)
        XCTAssertEqual(up.y, 0.45, accuracy: 0.0001)
        XCTAssertEqual(CameraTextLayout.nudged(CGPoint(x: 1, y: 0), dx: 1, dy: -1), CGPoint(x: 1, y: 0))
        XCTAssertEqual(CameraTextLayout.nudged(CGPoint(x: 0.02, y: 0.99), dx: -1, dy: 1), CGPoint(x: 0, y: 1))
    }

    func testASteppedScaleGrowsAndShrinksByTheTokensFactorWithinItsBounds() {
        XCTAssertEqual(MsgrMetric.cameraSendEditTextScaleStep, 1.25)

        XCTAssertEqual(CameraTextLayout.stepped(scale: 1, larger: true), 1.25, accuracy: 0.0001)
        XCTAssertEqual(CameraTextLayout.stepped(scale: 1.25, larger: false), 1, accuracy: 0.0001)
        XCTAssertEqual(CameraTextLayout.stepped(scale: 4, larger: true), CameraTextItem.maximumScale)
        XCTAssertEqual(CameraTextLayout.stepped(scale: 0.5, larger: false), CameraTextItem.minimumScale)
    }
}
