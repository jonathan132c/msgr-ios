import Foundation
@testable import MsgrCameraFeature
import MsgrDesign
import XCTest

/// MSGR-31.16-IOS: the review's edit tools over its ONE edit list — Crop and rotate toggles (its pressed state), a clip
/// offers only Add text (MSGR-31.18-IOS) and refuses every crop and turn, Send hands the seam the FLATTENED photo
/// (never the capture's own bytes once edited, and the capture's file is never rewritten), a photo that cannot be
/// flattened sends nothing and keeps its
/// file, and Back leaves no edit behind on disk. Also the toolbar's strings and its white-with-dark-ink style.
@MainActor
final class CameraSendModelEditTests: XCTestCase {
    private var base: URL?

    override func setUp() async throws {
        base = try makeTemporaryBase()
    }

    override func tearDown() async throws {
        if let base {
            try? FileManager.default.removeItem(at: base)
        }
    }

    private static let recipients = [CameraSendRecipient(id: "c-mara", title: "Mara Okafor")]

    private struct Harness {
        let model: CameraSendModel
        let store: CameraCaptureStore
        let seams: RecordingSendSeams
        let events: EventLog
    }

    private func harness(data: Data? = nil, kind: CameraCaptureKind = .photo) async throws -> Harness {
        let store = try CameraCaptureStore(base: XCTUnwrap(base))
        let bytes = try data ?? CameraEditFixture.encoded(width: 960, height: 600)
        let capture = try store.write(bytes, kind: kind)
        let seams = RecordingSendSeams(recipients: Self.recipients)
        let events = EventLog()
        let model = CameraSendModel(
            destination: .chatList, capture: capture, seams: seams.seams, store: store,
            onBack: { events.append("back") }, onClose: { events.append("close") }, onSend: { events.append("send") }
        )
        await model.start()
        return Harness(model: model, store: store, seams: seams, events: events)
    }

    // MARK: The tool

    func testCropAndRotateTogglesItsPressedState() async throws {
        let model = try await harness().model
        XCTAssertTrue(model.showsEditTools)
        XCTAssertFalse(model.isActive(.cropRotate))

        model.toggleTool(.cropRotate)
        XCTAssertTrue(model.isActive(.cropRotate), "a tap did not make Crop and rotate the active tool")
        model.toggleTool(.cropRotate)
        XCTAssertFalse(model.isActive(.cropRotate), "a second tap did not put it away")
    }

    func testRatiosAndRotationLandInTheEditList() async throws {
        let model = try await harness().model

        model.setCrop(.square)
        model.rotate()

        XCTAssertEqual(model.editList, CameraEditList(quarterTurns: 1, crop: .square))
    }

    /// MSGR-31.18-IOS: a clip's toolbar offers only Add text; Crop and rotate stays refused.
    func testAClipOffersOnlyAddTextAndRefusesCropAndRotate() async throws {
        let model = try await harness(data: Data("clip".utf8), kind: .video).model

        XCTAssertTrue(model.showsEditTools, "a clip shows no toolbar, so Add text is unreachable")
        XCTAssertEqual(model.availableTools, [.addText], "a clip's toolbar is not only Add text")
        model.toggleTool(.cropRotate)
        model.toggleTool(.draw)
        model.setCrop(.square)
        model.rotate()
        XCTAssertNil(model.activeTool, "Crop and rotate or Draw became active on a clip")
        XCTAssertFalse(model.editList.hasGeometryEdits, "a clip took a crop or a turn")
        XCTAssertTrue(model.editList.isIdentity)

        model.toggleTool(.addText)
        XCTAssertTrue(model.isActive(.addText), "Add text is refused for a clip")
    }

    func testAPhotoOffersCropAndRotateDrawThenAddText() async throws {
        let model = try await harness().model

        XCTAssertEqual(model.availableTools, [.cropRotate, .draw, .addText, .blurFaces])
        model.toggleTool(.cropRotate)
        model.toggleTool(.addText)
        XCTAssertTrue(model.isActive(.addText), "Add text did not replace Crop and rotate as the active tool")
        XCTAssertFalse(model.isActive(.cropRotate))
    }

    // MARK: Send flattens; the file is never rewritten

    func testSendHandsTheSeamTheFlattenedPhoto() async throws {
        let harness = try await harness()
        let model = harness.model
        let original = try XCTUnwrap(model.capture).data
        model.setCrop(.square)
        model.rotate()
        model.toggle(Self.recipients[0])

        model.send()
        await model.sendTask?.value

        let sent = try XCTUnwrap(harness.seams.sent.first, "nothing was sent")
        XCTAssertNotEqual(sent.capture.data, original, "the unedited original was sent")
        let expected = try CameraEditFlattener.flatten(original, edits: CameraEditList(quarterTurns: 1, crop: .square))
        XCTAssertEqual(sent.capture.data, expected, "the seam did not get the flatten of this edit list")
        let image = try CameraEditFixture.decodedAsStored(sent.capture.data)
        XCTAssertEqual(image.width, image.height, "the sent photo is not square")
        XCTAssertEqual(sent.capture.fileURL, model.capture?.fileURL)
    }

    /// A send whose story post failed keeps the capture's file (MSGR-31.14-IOS), so its bytes can be read back after.
    func testAnEditedSendNeverRewritesTheCapturesFile() async throws {
        let store = try CameraCaptureStore(base: XCTUnwrap(base))
        let capture = try store.write(CameraEditFixture.encoded(width: 960, height: 600))
        let onDisk = try Data(contentsOf: capture.fileURL)
        let model = CameraSendModel(
            destination: .chatList,
            capture: capture,
            seams: CameraSendSeams(
                recipients: { [] }, send: { _ in CameraSendResult(storyFailed: true) }, hdDefault: { false }
            ),
            store: store, onBack: {}, onClose: {}, onSend: {}
        )
        model.setCrop(.fourThree)
        model.toggleMyStory()

        model.send()
        await model.sendTask?.value

        XCTAssertEqual(try Data(contentsOf: capture.fileURL), onDisk, "an edit was written into the capture")
        XCTAssertEqual(captureFiles(in: store).count, 1, "an edit wrote a second file")
    }

    func testAnUneditedSendHandsTheSeamTheCapturesOwnBytes() async throws {
        let harness = try await harness()
        harness.model.toggle(Self.recipients[0])

        harness.model.send()
        await harness.model.sendTask?.value

        XCTAssertEqual(harness.seams.sent.first?.capture, harness.model.capture)
    }

    func testAPhotoThatCannotBeFlattenedSendsNothingAndKeepsItsFile() async throws {
        let harness = try await harness(data: Data("not an image".utf8))
        let model = harness.model
        model.setCrop(.square)
        model.toggle(Self.recipients[0])

        model.send()
        await model.sendTask?.value

        XCTAssertEqual(harness.seams.sent, [], "the unedited original was sent in place of the edit")
        XCTAssertEqual(captureFiles(in: harness.store).count, 1, "a failed flatten deleted the capture")
        XCTAssertEqual(harness.events.entries, ["send", "close"])
    }

    // MARK: Back

    func testBackAfterEditsLeavesOnlyTheCaptureForTheCameraToDiscard() async throws {
        let harness = try await harness()
        harness.model.toggleTool(.cropRotate)
        harness.model.setCrop(.sixteenNine)
        harness.model.rotate()

        harness.model.back()

        XCTAssertEqual(harness.events.entries, ["back"], "Back asked or closed instead of returning to the camera")
        XCTAssertEqual(captureFiles(in: harness.store).count, 1, "an edit was written to the temporary directory")
        XCTAssertEqual(harness.seams.sent, [])
    }

    // MARK: Presenter and style

    func testTheToolbarStrings() {
        XCTAssertEqual(CameraSendPresenter.toolLabel(.cropRotate), "Crop and rotate")
        XCTAssertEqual(CameraSendPresenter.toolGlyph(.cropRotate), "⌗")
        XCTAssertEqual(CameraSendPresenter.editToolbarLabel, "Edit")
        XCTAssertEqual(
            CameraCrop.presets.compactMap(CameraSendPresenter.cropLabel), ["Original", "Square", "4:3", "16:9"]
        )
        XCTAssertNil(CameraSendPresenter.cropLabel(.free(CGRect(x: 0, y: 0, width: 0.5, height: 0.5))))
        XCTAssertEqual(CameraSendPresenter.rotateLabel, "Rotate 90 degrees")
        XCTAssertEqual(CameraCrop.presets.map(CameraEditPanel.slug), ["original", "square", "4-3", "16-9"])
        XCTAssertEqual(CameraEditTool.cropRotate.identifier, "camera-edit-crop-rotate")
        // MSGR-31.17-IOS: Draw follows Crop and rotate on the same chip.
        XCTAssertEqual(CameraSendPresenter.toolLabel(.draw), "Draw")
        XCTAssertEqual(CameraSendPresenter.toolGlyph(.draw), "✎")
        XCTAssertEqual(CameraEditTool.draw.identifier, "camera-edit-draw")
        // MSGR-31.18-IOS: the artboard's `['text', 'Add text', 'Aa']`, after Draw.
        XCTAssertEqual(CameraSendPresenter.toolLabel(.addText), "Add text")
        XCTAssertEqual(CameraSendPresenter.toolGlyph(.addText), "Aa")
        XCTAssertEqual(CameraEditTool.addText.identifier, "camera-edit-add-text")
    }

    func testAnActiveToolIsWhiteWithDarkInkOnTheDarkChipOtherwise() {
        XCTAssertEqual(CameraSendStyle.toolFill(active: true), MsgrColor.cameraPillSelected)
        XCTAssertEqual(CameraSendStyle.toolInk(active: true), MsgrColor.cameraPillSelectedInk)
        XCTAssertEqual(CameraSendStyle.toolFill(active: false), MsgrColor.cameraChip)
        XCTAssertEqual(CameraSendStyle.toolInk(active: false), MsgrColor.cameraInk)
    }

    func testEachToolIsA44PointButtonSixPointsApart() {
        XCTAssertEqual(CameraSendStyle.editButtonSize, 44)
        XCTAssertGreaterThanOrEqual(CameraSendStyle.editButtonSize, MsgrMetric.minHitTarget)
        XCTAssertEqual(CameraSendStyle.editCornerRadius, 15)
        XCTAssertEqual(CameraSendStyle.editGap, 6)
        XCTAssertEqual(MsgrMetric.cameraSendEditGlyphTextSize, 15)
        XCTAssertGreaterThanOrEqual(CameraSendStyle.editPillHeight, MsgrMetric.minHitTarget)
        XCTAssertGreaterThanOrEqual(CameraSendStyle.editPillMinWidth, MsgrMetric.minHitTarget)
    }
}
