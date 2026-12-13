import CoreGraphics
import CoreText
import Foundation
@testable import MsgrCameraFeature
import MsgrDesign
import XCTest

/// MSGR-31.18-IOS AC1, over the edit list: a text item added on a photo, dragged and pinch-resized, is flattened into
/// the picture — it CONTAINS the text (ink inside its glyph box and nowhere else), AT THE MOVED POSITION (the ink moves
/// by exactly the drag's share of the picture), AT THE SCALE (the ink is the glyph height of the pinched size) and IN
/// THE DISPLAY FONT (the pixels match a Bricolage reference drawn here, and differ from a Helvetica one at the same
/// place). The fixture is a solid black 800 × 600 JPEG, so luma above 128 is the text's white ink.
final class CameraEditTextFlattenTests: XCTestCase {
    private static let size = CGSize(width: 800, height: 600)
    private static let text = "HELLO"
    /// The fitted preview a 390 pt wide screen draws the 800 × 600 photo at: a drag is measured over it.
    private static let fitted = CGRect(x: 0, y: 0, width: 390, height: 292.5)

    override func setUp() async throws {
        guard CameraTextFixture.registerDisplayFont() else {
            XCTFail("\(MsgrFont.displayBold) is not registered from App/Fonts")
            return
        }
    }

    /// The photo flattened with "HELLO" added, then dragged by `drag` points and pinched by `pinch`, through the same
    /// pure helpers the review's gestures call.
    private func flattened(
        drag: CGSize = .zero, pinch: CGFloat = 1, size: CGSize = CameraEditTextFlattenTests.size
    ) throws -> (LumaMap, CameraTextItem) {
        var list = CameraEditList()
        let id = try XCTUnwrap(list.addText(Self.text))
        let start = try XCTUnwrap(list.texts.first)
        list.moveText(id: id, to: CameraTextLayout.movedCenter(from: start.center, translation: drag, in: Self.fitted))
        list.scaleText(id: id, to: CameraTextLayout.scaled(from: start.scale, magnification: pinch))
        let photo = try CameraTextFixture.solid(width: Int(size.width), height: Int(size.height))
        let data = try CameraEditFlattener.flatten(photo, edits: list)
        return try (LumaMap(CameraTextFixture.decode(data)), XCTUnwrap(list.texts.first))
    }

    /// Where the item's glyphs should land on a `size` picture, from CoreText's own glyph bounds.
    private func expectedBox(_ item: CameraTextItem, size: CGSize = CameraEditTextFlattenTests.size) -> CGRect {
        CameraTextFixture.glyphBox(
            item.text, size: CameraTextLayout.fontSize(for: item, pictureSize: size),
            center: CameraTextLayout.pixelCenter(for: item, pictureSize: size)
        )
    }

    private func assertBox(_ actual: CGRect?, _ expected: CGRect, accuracy: CGFloat = 3, _ message: String) {
        guard let actual else { return XCTFail("\(message): no ink at all") }
        XCTAssertEqual(actual.minX, expected.minX, accuracy: accuracy, "\(message): left edge \(actual) vs \(expected)")
        XCTAssertEqual(actual.minY, expected.minY, accuracy: accuracy, "\(message): top edge \(actual) vs \(expected)")
        XCTAssertEqual(
            actual.maxX,
            expected.maxX,
            accuracy: accuracy,
            "\(message): right edge \(actual) vs \(expected)"
        )
        XCTAssertEqual(
            actual.maxY,
            expected.maxY,
            accuracy: accuracy,
            "\(message): bottom edge \(actual) vs \(expected)"
        )
    }

    // MARK: AC1

    func testTheFlattenedPhotoContainsTheTextInsideItsGlyphBoxOnly() throws {
        let (luma, item) = try flattened()
        let expected = expectedBox(item)

        XCTAssertGreaterThan(luma.count(above: 128, in: expected), 500, "the text was not drawn into the photo")
        assertBox(luma.inkBox(above: 128), expected, "the ink is not the text's glyph box")
    }

    func testTheTextIsFlattenedAtTheDraggedPosition() throws {
        let (unmovedLuma, unmoved) = try flattened()
        let (movedLuma, moved) = try flattened(drag: CGSize(width: -97.5, height: 58.5))
        XCTAssertEqual(moved.center.x, 0.25, accuracy: 0.0001)
        XCTAssertEqual(moved.center.y, 0.7, accuracy: 0.0001)

        let before = try XCTUnwrap(unmovedLuma.inkBox(above: 128), "no ink before the drag")
        let after = try XCTUnwrap(movedLuma.inkBox(above: 128), "no ink after the drag")

        assertBox(after, expectedBox(moved), "the dragged text is not at its new place")
        XCTAssertEqual(after.midX - before.midX, -200, accuracy: 2, "the drag did not move the text a quarter left")
        XCTAssertEqual(after.midY - before.midY, 120, accuracy: 2, "the drag did not move the text a fifth down")
        XCTAssertEqual(movedLuma.count(above: 128, in: expectedBox(unmoved)), 0, "ink stayed at the old place")
    }

    func testTheTextIsFlattenedAtThePinchedScale() throws {
        let (plainLuma, plain) = try flattened()
        let (pinchedLuma, pinched) = try flattened(pinch: 2)
        XCTAssertEqual(pinched.scale, 2)

        let before = try XCTUnwrap(plainLuma.inkBox(above: 128))
        let after = try XCTUnwrap(pinchedLuma.inkBox(above: 128))

        assertBox(after, expectedBox(pinched), "the pinched text is not its scaled glyph box")
        XCTAssertEqual(after.height, expectedBox(pinched).height, accuracy: 2)
        XCTAssertEqual(after.height / before.height, 2, accuracy: 0.1, "the pinch did not double the text")
        XCTAssertEqual(before.height, expectedBox(plain).height, accuracy: 2)
    }

    func testTheTextIsDrawnInTheDisplayFontNotAnotherFace() throws {
        let (luma, item) = try flattened(pinch: 2)
        let pointSize = CameraTextLayout.fontSize(for: item, pictureSize: Self.size)
        let center = CameraTextLayout.pixelCenter(for: item, pictureSize: Self.size)
        let region = expectedBox(item).insetBy(dx: -6, dy: -6)

        let bricolage = try LumaMap(CameraTextFixture.reference(
            Self.text, fontName: MsgrFont.displayBold, pointSize: pointSize, center: center, size: Self.size
        ))
        let helvetica = try LumaMap(CameraTextFixture.reference(
            Self.text, fontName: "Helvetica-Bold", pointSize: pointSize, center: center, size: Self.size
        ))
        let sameFace = luma.meanDifference(to: bricolage, in: region)
        let otherFace = luma.meanDifference(to: helvetica, in: region)

        XCTAssertLessThan(sameFace, 6, "the flattened text does not match the display font's rendering")
        XCTAssertGreaterThan(otherFace, 20, "the font check cannot tell Bricolage from Helvetica (\(otherFace))")
        XCTAssertGreaterThan(otherFace, sameFace * 3)
    }

    func testTheRendererResolvesTheDisplayFaceAndRefusesAnyOther() throws {
        let font = try CameraTextRenderer.displayFont(size: 32)
        XCTAssertEqual(CTFontCopyPostScriptName(font) as String, "BricolageGrotesque-Bold")
        XCTAssertEqual(MsgrFont.displayBold, "BricolageGrotesque-Bold")

        XCTAssertThrowsError(try CameraTextRenderer.displayFont(size: 32, fontName: "Nope-Bold")) { error in
            XCTAssertEqual(error as? CameraEditFlattenError, .fontUnavailable)
        }
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 40, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        let item = CameraTextItem(id: 0, text: "Hi")
        XCTAssertThrowsError(try CameraTextRenderer.draw(
            [item], in: context, pictureSize: CGSize(width: 40, height: 40),
            ink: CameraSendStyle.textInkCG, fontName: "Nope-Bold"
        )) { error in
            XCTAssertEqual(error as? CameraEditFlattenError, .fontUnavailable, "the renderer fell back to a face")
        }
    }

    func testTheTextLandsOnTheSameShareOfThePictureAtAnyResolution() throws {
        let double = CGSize(width: 1600, height: 1200)
        let (small, _) = try flattened(drag: CGSize(width: -97.5, height: 58.5))
        let (large, item) = try flattened(drag: CGSize(width: -97.5, height: 58.5), size: double)

        let smallBox = try XCTUnwrap(small.inkBox(above: 128))
        let largeBox = try XCTUnwrap(large.inkBox(above: 128))

        assertBox(largeBox, expectedBox(item, size: double), accuracy: 4, "the full-resolution text is misplaced")
        XCTAssertEqual(largeBox.midX, smallBox.midX * 2, accuracy: 3)
        XCTAssertEqual(largeBox.midY, smallBox.midY * 2, accuracy: 3)
        XCTAssertEqual(largeBox.height, smallBox.height * 2, accuracy: 3)
    }

    func testTextIsDrawnOverTheTurnedAndCroppedPicture() throws {
        var list = CameraEditList(quarterTurns: 1, crop: .square)
        list.addText(Self.text)
        let photo = try CameraTextFixture.solid(width: 800, height: 600)

        let image = try CameraTextFixture.decode(CameraEditFlattener.flatten(photo, edits: list))

        XCTAssertEqual(image.width, 600)
        XCTAssertEqual(image.height, 600, "the text pass changed the cropped size")
        let item = try XCTUnwrap(list.texts.first)
        let square = CGSize(width: 600, height: 600)
        let expected = CameraTextFixture.glyphBox(
            item.text, size: CameraTextLayout.fontSize(for: item, pictureSize: square),
            center: CameraTextLayout.pixelCenter(for: item, pictureSize: square)
        )
        try assertBox(LumaMap(image).inkBox(above: 128), expected, "the text is not placed on the edited picture")
    }

    func testABlankDraftLeavesThePhotoUntouchedAndATextOnlyListReEncodesIt() throws {
        let photo = try CameraTextFixture.solid(width: 80, height: 60)
        var blank = CameraEditList()
        blank.addText("  ")
        XCTAssertEqual(try CameraEditFlattener.flatten(photo, edits: blank), photo)

        var captioned = CameraEditList()
        captioned.addText("Hi")
        XCTAssertNotEqual(
            try CameraEditFlattener.flatten(photo, edits: captioned), photo, "a text-only edit sent the original bytes"
        )
    }
}
