import CoreGraphics
import Foundation
@testable import MsgrCameraFeature
import MsgrDesign
import XCTest

/// MSGR-31.17-IOS: Draw through the review's model — three strokes drawn and one Undo stroke leave two in THE edit list
/// (AC1 at the model), a clip refuses every Draw call, Draw is a pressed-state toggle sharing the one active-tool slot
/// with Crop and rotate, the swipe-down discard is off while Draw is active, Send flattens the drawn list, and the
/// presenter / style values the panel draws with.
@MainActor
final class CameraSendModelDrawTests: XCTestCase {
    private var base: URL?
    /// The 30 × 40 capture shown 300 × 400 pt: one point is a tenth of a pixel.
    private let fitted = CGRect(x: 0, y: 0, width: 300, height: 400)
    private let pixels = CGSize(width: 30, height: 40)

    override func setUp() async throws {
        base = try makeTemporaryBase()
    }

    override func tearDown() async throws {
        if let base {
            try? FileManager.default.removeItem(at: base)
        }
    }

    private static let recipients = [CameraSendRecipient(id: "c-mara", title: "Mara Okafor")]

    private func model(
        kind: CameraCaptureKind = .photo, seams: RecordingSendSeams? = nil
    ) async throws -> CameraSendModel {
        let store = try CameraCaptureStore(base: XCTUnwrap(base))
        let bytes = try kind == .photo ? CameraEditFixture.encoded(width: 30, height: 40) : Data("clip".utf8)
        let seams = seams ?? RecordingSendSeams(recipients: Self.recipients)
        let model = try CameraSendModel(
            destination: .chatList, capture: store.write(bytes, kind: kind), seams: seams.seams, store: store,
            onBack: {}, onClose: {}, onSend: {}
        )
        await model.start()
        return model
    }

    private func draw(_ model: CameraSendModel, from start: CGPoint, to end: CGPoint) {
        model.continueStroke(at: start, fitted: fitted, pixelSize: pixels)
        model.continueStroke(at: end, fitted: fitted, pixelSize: pixels)
        model.endStroke(fitted: fitted, pixelSize: pixels)
    }

    // MARK: AC1 through the model

    func testThreeDrawnStrokesAndUndoLeaveTwoInTheEditList() async throws {
        let model = try await model()
        model.toggleTool(.draw)
        draw(model, from: CGPoint(x: 30, y: 40), to: CGPoint(x: 270, y: 40))
        model.setPenColor(.inkBlue)
        draw(model, from: CGPoint(x: 30, y: 200), to: CGPoint(x: 270, y: 200))
        model.setPenWidth(.thick)
        draw(model, from: CGPoint(x: 30, y: 360), to: CGPoint(x: 270, y: 360))
        XCTAssertEqual(model.editList.strokes.count, 3)
        let firstTwo = Array(model.editList.strokes.prefix(2))

        model.undoStroke()

        XCTAssertEqual(model.editList.strokes.count, 2, "three strokes and one Undo stroke did not leave two")
        XCTAssertEqual(model.editList.strokes, firstTwo, "Undo stroke did not remove the last stroke")
        XCTAssertEqual(model.editList.strokes.map(\.color), [.white, .inkBlue])
        XCTAssertTrue(model.canUndoStroke)
    }

    func testAStrokeLandsInRotatedPictureUnitsWithThePensWidthShare() async throws {
        let model = try await model()
        model.toggleTool(.draw)

        draw(model, from: CGPoint(x: 150, y: 100), to: CGPoint(x: 150, y: 300))

        let stroke = try XCTUnwrap(model.editList.strokes.first)
        XCTAssertEqual(stroke.points, [CGPoint(x: 0.5, y: 0.25), CGPoint(x: 0.5, y: 0.75)])
        // Medium is 8 pt on screen = 0.8 px of the 30 px short side.
        XCTAssertEqual(stroke.width, 0.8 / 30, accuracy: 1e-9)
        XCTAssertEqual(stroke.color, .white)
        XCTAssertEqual(model.pendingStroke, [], "the drawn stroke stayed pending")
    }

    func testNoStrokeIsTakenWhileDrawIsNotActive() async throws {
        let model = try await model()

        draw(model, from: CGPoint(x: 10, y: 10), to: CGPoint(x: 200, y: 200))
        model.toggleTool(.cropRotate)
        draw(model, from: CGPoint(x: 10, y: 10), to: CGPoint(x: 200, y: 200))

        XCTAssertEqual(model.editList.strokes, [])
        XCTAssertTrue(model.editList.isIdentity)
    }

    func testSwitchingToolsNeverCommitsAPendingStroke() async throws {
        let model = try await model()
        model.toggleTool(.draw)
        model.continueStroke(at: CGPoint(x: 10, y: 10), fitted: fitted, pixelSize: pixels)

        model.toggleTool(.draw)
        model.endStroke(fitted: fitted, pixelSize: pixels)

        XCTAssertEqual(model.pendingStroke, [])
        XCTAssertEqual(model.editList.strokes, [], "a stroke was committed after Draw was put away")
    }

    // MARK: Clip, toggle, swipe

    func testAClipRefusesStrokesUndoAndPenChanges() async throws {
        let model = try await model(kind: .video)

        model.toggleTool(.draw)
        draw(model, from: CGPoint(x: 10, y: 10), to: CGPoint(x: 200, y: 200))
        model.setPenColor(.warn1)
        model.setPenWidth(.thin)
        model.undoStroke()

        // MSGR-31.18-IOS: a clip's toolbar is shown (Add text) but never offers Draw.
        XCTAssertFalse(model.isAvailable(.draw), "Draw is offered for a clip")
        XCTAssertNil(model.activeTool)
        XCTAssertEqual(model.editList.strokes, [])
        XCTAssertEqual(model.penColor, .white)
        XCTAssertEqual(model.penWidth, .medium)
        XCTAssertFalse(model.canUndoStroke)
    }

    func testDrawTogglesItsPressedStateAndIsTheOnlyActiveTool() async throws {
        let model = try await model()
        model.toggleTool(.cropRotate)

        model.toggleTool(.draw)

        XCTAssertTrue(model.isActive(.draw), "a tap did not make Draw the active tool")
        XCTAssertFalse(model.isActive(.cropRotate), "Crop and rotate stayed active beside Draw")
        model.toggleTool(.draw)
        XCTAssertFalse(model.isActive(.draw), "a second tap did not put Draw away")
    }

    func testTheSwipeDownDiscardIsOffWhileAToolIsActive() async throws {
        let model = try await model()
        XCTAssertTrue(model.allowsDismissSwipe)

        model.toggleTool(.draw)
        XCTAssertFalse(model.allowsDismissSwipe, "a stroke drawn downwards would ask to discard")
        model.toggleTool(.cropRotate)
        XCTAssertFalse(model.allowsDismissSwipe, "a free crop drawn downwards would ask to discard")
        model.toggleTool(.cropRotate)
        XCTAssertTrue(model.allowsDismissSwipe)
    }

    // MARK: Send

    func testSendHandsTheSeamTheFlattenWithTheStroke() async throws {
        let seams = RecordingSendSeams(recipients: Self.recipients)
        let model = try await model(seams: seams)
        model.toggleTool(.draw)
        draw(model, from: CGPoint(x: 30, y: 200), to: CGPoint(x: 270, y: 200))
        model.continueStroke(at: CGPoint(x: 10, y: 10), fitted: fitted, pixelSize: pixels)
        model.toggle(Self.recipients[0])

        model.send()
        await model.sendTask?.value

        let sent = try XCTUnwrap(seams.sent.first, "nothing was sent")
        let original = try XCTUnwrap(model.capture).data
        XCTAssertNotEqual(sent.capture.data, original, "the undrawn original was sent")
        let committedOnly = try CameraEditFlattener.flatten(original, edits: model.editList)
        XCTAssertEqual(model.editList.strokes.count, 1, "the pending stroke reached the edit list")
        XCTAssertEqual(sent.capture.data, committedOnly, "the seam did not get the flatten of the committed strokes")
    }

    // MARK: Presenter and style

    func testTheDrawStrings() {
        XCTAssertEqual(CameraSendPresenter.toolLabel(.draw), "Draw")
        XCTAssertEqual(CameraSendPresenter.toolGlyph(.draw), "✎")
        XCTAssertEqual(CameraEditTool.draw.identifier, "camera-edit-draw")
        XCTAssertEqual(
            CameraEditTool.allCases, [.cropRotate, .draw, .addText, .blurFaces], "not the design's tools order"
        )
        XCTAssertEqual(CameraSendPresenter.undoStrokeLabel, "Undo stroke")
        XCTAssertEqual(
            CameraPenWidth.allCases.map(CameraSendPresenter.penWidthLabel), ["Thin pen", "Medium pen", "Thick pen"]
        )
        XCTAssertEqual(
            CameraPenColor.allCases.map(CameraSendPresenter.penColorLabel), ["White", "Blue", "Purple", "Red", "Green"]
        )
        let slugs = ["white", "ink-blue", "ink-purple", "warn-1", "tint-green"]
        XCTAssertEqual(CameraPenColor.allCases.map(CameraDrawPanel.slug), slugs)
        XCTAssertEqual(CameraSendPresenter.strokeCountValue(0), "No strokes")
        XCTAssertEqual(CameraSendPresenter.strokeCountValue(1), "1 stroke")
        XCTAssertEqual(CameraSendPresenter.strokeCountValue(3), "3 strokes")
        XCTAssertEqual(CameraSendPresenter.drawAreaLabel, "Drawing area")
    }

    func testThePenStyleMapsToTheDesignTokens() {
        XCTAssertEqual(CameraPenWidth.allCases.map(CameraSendStyle.penWidth), [4, 8, 14])
        XCTAssertEqual(
            CameraPenColor.allCases.map(CameraSendStyle.penInk), [.white, .inkBlue, .inkPurple, .warn1, .tintGreen]
        )
        for color in CameraPenColor.allCases {
            XCTAssertEqual(CameraSendStyle.penColor(color), CameraSendStyle.penInk(color).color, "\(color)")
            XCTAssertEqual(CameraSendStyle.penCGColor(color), CameraSendStyle.penInk(color).cgColor, "\(color)")
        }
        XCTAssertGreaterThanOrEqual(CameraSendStyle.swatchSize, MsgrMetric.minHitTarget)
        XCTAssertEqual(CameraSendStyle.swatchRingInk, MsgrColor.cameraPillSelected)
        XCTAssertEqual(CameraSendStyle.undoOpacity(enabled: true), 1)
        XCTAssertEqual(CameraSendStyle.undoOpacity(enabled: false), MsgrMetric.cameraSendDisabledRowOpacity)
    }
}
