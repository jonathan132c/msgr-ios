import CoreGraphics
import Foundation
@testable import MsgrCameraFeature
import MsgrDesign
import XCTest

/// MSGR-31.18-IOS: Add text in the review model — the tool toggles and starts an empty draft, Done places the draft at
/// the centre and puts the tool away, a drag and a pinch land in the ONE edit list, and Send hands the seam the photo
/// flattened with its text, or a NEW clip with the text burned in: that clip lives in the capture directory while the
/// seam runs and is deleted after it on every path, while the capture's own file keeps its rules (deleted after a
/// sent send, kept after a failed or story-failed one). A clip that cannot be burned sends nothing.
@MainActor
final class CameraSendModelTextTests: XCTestCase {
    private var base: URL?
    private nonisolated static let recipients = [CameraSendRecipient(id: "c-mara", title: "Mara Okafor")]

    override func setUp() async throws {
        base = try makeTemporaryBase()
        guard CameraTextFixture.registerDisplayFont() else {
            XCTFail("\(MsgrFont.displayBold) is not registered from App/Fonts")
            return
        }
    }

    override func tearDown() async throws {
        if let base {
            try? FileManager.default.removeItem(at: base)
        }
    }

    /// What the seam saw while it ran: each request, and whether its capture's file existed then.
    private final class SeamProbe: @unchecked Sendable {
        private let lock = NSLock()
        private var seen: [(CameraSendRequest, Bool)] = []
        let outcome: Result<CameraSendResult, Error>

        init(_ outcome: Result<CameraSendResult, Error> = .success(CameraSendResult())) {
            self.outcome = outcome
        }

        var requests: [CameraSendRequest] {
            lock.withLock { seen.map(\.0) }
        }

        var fileExistedDuringSend: [Bool] {
            lock.withLock { seen.map(\.1) }
        }

        var seams: CameraSendSeams {
            CameraSendSeams(
                recipients: { CameraSendModelTextTests.recipients },
                send: { [self] request in
                    let exists = FileManager.default.fileExists(atPath: request.capture.fileURL.path)
                    lock.withLock { seen.append((request, exists)) }
                    return try outcome.get()
                },
                hdDefault: { false }
            )
        }
    }

    private struct Failure: Error {}

    private func makeModel(
        _ data: Data, kind: CameraCaptureKind, probe: SeamProbe = SeamProbe()
    ) async throws -> (CameraSendModel, CameraCaptureStore) {
        let store = try CameraCaptureStore(base: XCTUnwrap(base))
        let capture = try store.write(data, kind: kind)
        let model = CameraSendModel(
            destination: .chatList, capture: capture, seams: probe.seams, store: store,
            onBack: {}, onClose: {}, onSend: {}
        )
        await model.start()
        model.toggle(Self.recipients[0])
        return (model, store)
    }

    private func clipModel(probe: SeamProbe) async throws -> (CameraSendModel, CameraCaptureStore) {
        let clip = try await CameraClipFixture.clip(in: XCTUnwrap(base))
        return try await makeModel(clip, kind: .video, probe: probe)
    }

    private func place(_ text: String, on model: CameraSendModel) {
        model.toggleTool(.addText)
        model.textDraft = text
        model.commitText()
    }

    // MARK: The tool and its draft

    func testAddTextTogglesStartsAnEmptyDraftAndDonePlacesItAtTheCentre() async throws {
        let (model, _) = try await makeModel(CameraEditFixture.encoded(width: 96, height: 60), kind: .photo)
        model.textDraft = "left over"

        model.toggleTool(.addText)
        XCTAssertTrue(model.isActive(.addText), "a tap did not make Add text the active tool")
        XCTAssertEqual(model.textDraft, "", "turning Add text on kept an old draft")
        XCTAssertTrue(model.suspendsDismissSwipe, "a swipe down discards while typing")
        model.textDraft = "Hello"
        model.commitText()

        XCTAssertNil(model.activeTool, "Done left Add text active")
        XCTAssertEqual(model.editList.texts.map(\.text), ["Hello"])
        XCTAssertEqual(model.editList.texts.first?.center, CGPoint(x: 0.5, y: 0.5))
        XCTAssertEqual(model.editList.texts.first?.scale, 1)
        XCTAssertTrue(model.suspendsDismissSwipe, "a drag moving the text would also discard the capture")
    }

    func testABlankDraftPlacesNothing() async throws {
        let (model, _) = try await makeModel(CameraEditFixture.encoded(width: 96, height: 60), kind: .photo)

        place("   ", on: model)

        XCTAssertEqual(model.editList.texts, [])
        XCTAssertTrue(model.editList.isIdentity)
        XCTAssertFalse(model.suspendsDismissSwipe)
    }

    func testADragAndAPinchLandInTheEditList() async throws {
        let (model, _) = try await makeModel(CameraEditFixture.encoded(width: 96, height: 60), kind: .photo)
        place("Hi", on: model)
        let item = try XCTUnwrap(model.editList.texts.first)

        model.moveText(id: item.id, to: CGPoint(x: 0.25, y: 0.7))
        model.scaleText(id: item.id, to: 2)

        XCTAssertEqual(model.editList.texts.first?.center, CGPoint(x: 0.25, y: 0.7))
        XCTAssertEqual(model.editList.texts.first?.scale, 2)
    }

    // MARK: Send: a photo

    func testAPhotoWithTextSendsItsFlattenAndKeepsTheCapturesFileUntouched() async throws {
        let probe = SeamProbe()
        let photo = try CameraTextFixture.solid(width: 400, height: 300)
        let (model, store) = try await makeModel(photo, kind: .photo, probe: probe)
        let original = try XCTUnwrap(model.capture).data
        place("Hi", on: model)
        let edits = model.editList

        model.send()
        await model.sendTask?.value

        let sent = try XCTUnwrap(probe.requests.first, "nothing was sent")
        XCTAssertEqual(sent.capture.data, try CameraEditFlattener.flatten(original, edits: edits))
        XCTAssertNotEqual(sent.capture.data, original, "the photo was sent without its text")
        XCTAssertEqual(captureFiles(in: store), [], "the sent capture was not deleted")
    }

    // MARK: Send: a clip

    func testAClipWithTextSendsANewBurnedClipFromTheStoreAndDeletesBothAfterASentSend() async throws {
        let probe = SeamProbe()
        let (model, store) = try await clipModel(probe: probe)
        let capture = try XCTUnwrap(model.capture)
        place("Hi", on: model)

        model.send()
        await model.sendTask?.value

        let sent = try XCTUnwrap(probe.requests.first, "nothing was sent")
        XCTAssertEqual(sent.capture.kind, capture.kind)
        XCTAssertNotEqual(sent.capture.fileURL, capture.fileURL, "the unburned clip was sent")
        XCTAssertEqual(
            sent.capture.fileURL.deletingLastPathComponent().standardizedFileURL, store.directory.standardizedFileURL
        )
        XCTAssertEqual(probe.fileExistedDuringSend, [true], "the burned clip was gone while the seam read it")
        XCTAssertEqual(captureFiles(in: store), [], "the burned clip or the capture outlived the send")
    }

    func testAFailedSendDeletesTheBurnedClipButKeepsTheCapture() async throws {
        let (model, store) = try await clipModel(probe: SeamProbe(.failure(Failure())))
        let kept = try XCTUnwrap(model.capture).fileURL.lastPathComponent
        place("Hi", on: model)

        model.send()
        await model.sendTask?.value

        XCTAssertEqual(captureFiles(in: store), [kept])
    }

    func testAStoryFailedSendDeletesTheBurnedClipButKeepsTheCapture() async throws {
        let (model, store) = try await clipModel(probe: SeamProbe(.success(CameraSendResult(storyFailed: true))))
        let kept = try XCTUnwrap(model.capture).fileURL.lastPathComponent
        place("Hi", on: model)

        model.send()
        await model.sendTask?.value

        XCTAssertEqual(captureFiles(in: store), [kept])
    }

    func testAClipThatCannotBeBurnedSendsNothingAndKeepsItsFile() async throws {
        let probe = SeamProbe()
        let (model, store) = try await makeModel(Data("clip".utf8), kind: .video, probe: probe)
        let kept = try XCTUnwrap(model.capture).fileURL.lastPathComponent
        place("Hi", on: model)

        model.send()
        await model.sendTask?.value

        XCTAssertEqual(probe.requests, [], "an unburned clip was sent in place of the edit")
        XCTAssertEqual(captureFiles(in: store), [kept])
    }

    func testAClipWithoutTextSendsTheCaptureAsItIs() async throws {
        let probe = SeamProbe()
        let (model, _) = try await clipModel(probe: probe)

        model.send()
        await model.sendTask?.value

        XCTAssertEqual(probe.requests.first?.capture, model.capture)
    }

    func testTheAddTextStrings() {
        XCTAssertEqual(CameraSendPresenter.textFieldLabel, "Text")
        XCTAssertEqual(CameraSendPresenter.textFieldPlaceholder, "Type your text")
        XCTAssertEqual(CameraSendPresenter.textDoneLabel, "Done")
        XCTAssertEqual(CameraSendPresenter.textItemHint, "Swipe up or down to resize. Use actions to move.")
        XCTAssertEqual(CameraSendPresenter.textItemMoveLeft, "Move left")
        XCTAssertEqual(CameraSendPresenter.textItemMoveRight, "Move right")
        XCTAssertEqual(CameraSendPresenter.textItemMoveUp, "Move up")
        XCTAssertEqual(CameraSendPresenter.textItemMoveDown, "Move down")
        XCTAssertEqual(CameraSendPresenter.textItemValue(scale: 1.25), "Size 125 %")
        XCTAssertEqual(CameraSendPresenter.textItemValue(scale: 0.5), "Size 50 %")
        XCTAssertEqual(CameraSendStyle.textInk, MsgrColor.cameraInk)
        XCTAssertGreaterThanOrEqual(CameraSendStyle.fieldHeight, MsgrMetric.minHitTarget)
        XCTAssertEqual(CameraSendStyle.textItemMinTarget, MsgrMetric.minHitTarget)
    }
}
