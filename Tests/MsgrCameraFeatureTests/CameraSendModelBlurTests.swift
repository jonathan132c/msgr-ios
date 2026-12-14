import CoreGraphics
import Foundation
@testable import MsgrCameraFeature
import MsgrDesign
import XCTest

/// MSGR-31.8-IOS: Blur faces through the review's model — turning the tool on detects the faces once, on the device,
/// and adds one blur area per face to THE edit list (AC1 at the model, over a real Vision pass on the two-face photo);
/// a drag adds an area and a tap removes it (AC3); a clip has no Blur faces; the areas outlive the tool, are sent
/// flattened, and Back leaves nothing behind. Every wait is on an effect's own signal (the detection task, a gate the
/// test opens), never a sleep.
@MainActor
final class CameraSendModelBlurTests: XCTestCase {
    private var base: URL?
    /// The 30 × 40 capture shown 300 × 400 pt: one point is a tenth of a pixel.
    private let fitted = CGRect(x: 0, y: 0, width: 300, height: 400)
    private let pixels = CGSize(width: 30, height: 40)
    private let faces = [
        CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.25),
        CGRect(x: 0.6, y: 0.25, width: 0.3, height: 0.25),
    ]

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

    /// A review over `data` (the 30 × 40 fixture by default) whose detector is `detect`; nil keeps the seam's default,
    /// the production Vision detector.
    private func harness(
        data: Data? = nil, kind: CameraCaptureKind = .photo,
        detect: (@Sendable (Data) async throws -> [CGRect])? = nil
    ) async throws -> Harness {
        let store = try CameraCaptureStore(base: XCTUnwrap(base))
        let bytes = try data ?? (kind == .photo ? CameraEditFixture.encoded(width: 30, height: 40) : Data("clip".utf8))
        let capture = try store.write(bytes, kind: kind)
        let recording = RecordingSendSeams(recipients: Self.recipients)
        let events = EventLog()
        let plain = recording.seams
        let seams = if let detect {
            CameraSendSeams(
                recipients: plain.recipients, send: plain.send, hdDefault: plain.hdDefault, detectFaces: detect
            )
        } else {
            plain
        }
        let model = CameraSendModel(
            destination: .chatList, capture: capture, seams: seams, store: store,
            onBack: {
                // The camera's Back: it deletes the capture's file.
                events.append("back")
                store.discard(capture)
            },
            onClose: { events.append("close") }, onSend: { events.append("send") }
        )
        await model.start()
        return Harness(model: model, store: store, seams: recording, events: events)
    }

    // MARK: AC1: two faces, two areas

    func testTappingBlurFacesOnTheTwoFaceFixtureCreatesTwoBlurAreas() async throws {
        let model = try await harness(data: TwoFaceFixture.data()).model

        model.toggleTool(.blurFaces)
        await model.detectionTask?.value

        XCTAssertNotEqual(model.faceDetection, .failed, "the on-device detector threw: no areas could be made")
        XCTAssertEqual(model.faceDetection, .finished(count: 2), "Vision did not find exactly the two faces")
        XCTAssertEqual(model.editList.blurs.count, 2, "two faces did not make two blur areas")
        XCTAssertEqual(model.editList.blurs.map(\.origin), [.detected, .detected])
        for area in model.editList.blurs {
            XCTAssertTrue(CGRect(x: 0, y: 0, width: 1, height: 1).contains(area.rect), "an area leaves the picture")
        }
        XCTAssertTrue(model.isActive(.blurFaces))
    }

    func testEachDetectedFaceBecomesOneAreaOverItsBox() async throws {
        let model = try await harness(detect: { [faces] _ in faces }).model

        model.toggleTool(.blurFaces)
        await model.detectionTask?.value

        XCTAssertEqual(model.faceDetection, .finished(count: 2))
        XCTAssertEqual(model.editList.blurs.count, 2)
        for (area, face) in zip(model.editList.blurs, faces) {
            XCTAssertTrue(area.rect.contains(face), "the area does not cover its face's box")
        }
    }

    func testAPhotoWithNoFaceFinishesWithNoAreaAndIsNotAFailure() async throws {
        let model = try await harness(detect: { _ in [] }).model

        model.toggleTool(.blurFaces)
        await model.detectionTask?.value

        XCTAssertEqual(model.faceDetection, .finished(count: 0))
        XCTAssertTrue(model.editList.blurs.isEmpty)
    }

    func testAFailedDetectionAddsNothingAndSaysSo() async throws {
        let model = try await harness(detect: { _ in throw CameraFaceDetectionError.detectionFailed }).model

        model.toggleTool(.blurFaces)
        await model.detectionTask?.value

        XCTAssertEqual(model.faceDetection, .failed)
        XCTAssertTrue(model.editList.blurs.isEmpty)
        XCTAssertTrue(model.isActive(.blurFaces), "the tool still works for a drag after a failed detection")
    }

    func testDetectionRunsOncePerCaptureWhateverTheToolDoes() async throws {
        let counter = DetectionCounter()
        let model = try await harness(detect: { [faces] _ in
            counter.record()
            return faces
        }).model

        model.toggleTool(.blurFaces)
        await model.detectionTask?.value
        model.toggleTool(.blurFaces)
        model.toggleTool(.blurFaces)
        await model.detectionTask?.value

        XCTAssertEqual(counter.count, 1, "the detector ran again for a capture it already read")
        XCTAssertEqual(model.editList.blurs.count, 2, "the areas were added twice")
    }

    func testARotateWhileTheDetectorRunsTurnsItsAreas() async throws {
        let gate = DetectionGate()
        let model = try await harness(detect: { [faces] _ in
            await gate.wait()
            return faces
        }).model

        model.toggleTool(.blurFaces)
        XCTAssertEqual(model.faceDetection, .detecting)
        model.rotate()
        gate.open()
        await model.detectionTask?.value

        // The faces were found in the upright picture; the picture is turned once, so each is turned too.
        let first = try XCTUnwrap(model.editList.blurs.first)
        XCTAssertEqual(model.editList.quarterTurns, 1)
        XCTAssertGreaterThan(first.rect.minX, 0.5, "the area stayed in the unturned picture's place")
        // A 0.3 × 0.25 box grown by 15 % a side is 0.39 × 0.325; turned, it is 0.325 wide and 0.39 tall.
        XCTAssertEqual(first.rect.width, 0.325, accuracy: 1e-9)
        XCTAssertEqual(first.rect.height, 0.39, accuracy: 1e-9)
    }

    // MARK: The toolbar and a clip

    func testBlurFacesTogglesItsPressedStateAndSharesTheOneActiveToolSlot() async throws {
        let model = try await harness(detect: { _ in [] }).model
        XCTAssertFalse(model.isActive(.blurFaces))

        model.toggleTool(.blurFaces)
        XCTAssertTrue(model.isActive(.blurFaces), "a tap did not make Blur faces the active tool")
        model.toggleTool(.draw)
        XCTAssertFalse(model.isActive(.blurFaces), "two tools were active")
        model.toggleTool(.blurFaces)
        model.toggleTool(.blurFaces)
        XCTAssertFalse(model.isActive(.blurFaces), "a second tap did not put it away")
    }

    func testAClipHasNoBlurFacesAndNeverDetects() async throws {
        let counter = DetectionCounter()
        let model = try await harness(kind: .video, detect: { _ in
            counter.record()
            return []
        }).model

        model.toggleTool(.blurFaces)
        model.startFaceDetection()
        model.addBlurArea(from: .zero, to: CGPoint(x: 200, y: 200), fitted: fitted, pixelSize: pixels)

        XCTAssertEqual(model.availableTools, [.addText], "a clip offers more than Add text")
        XCTAssertFalse(model.isAvailable(.blurFaces))
        XCTAssertNil(model.activeTool)
        XCTAssertEqual(model.faceDetection, .idle)
        XCTAssertNil(model.detectionTask)
        XCTAssertEqual(counter.count, 0)
        XCTAssertTrue(model.editList.blurs.isEmpty)
    }

    func testTheSwipeDownDiscardIsOffWhileBlurFacesIsActive() async throws {
        let model = try await harness(detect: { _ in [] }).model
        XCTAssertTrue(model.allowsDismissSwipe)

        model.toggleTool(.blurFaces)

        XCTAssertFalse(model.allowsDismissSwipe, "a drag that adds a blur area would ask to discard")
    }

    // MARK: AC3: a drag adds, a tap removes

    func testADragAddsAnAreaAndATapOnItRemovesOnlyThatOne() async throws {
        let model = try await harness(detect: { [faces] _ in faces }).model
        model.toggleTool(.blurFaces)
        await model.detectionTask?.value
        XCTAssertEqual(model.editList.blurs.count, 2)

        // A drag across an empty lower part of the 300 × 400 preview.
        model.addBlurArea(from: CGPoint(x: 60, y: 300), to: CGPoint(x: 240, y: 380), fitted: fitted, pixelSize: pixels)

        XCTAssertEqual(model.editList.blurs.count, 3, "a drag did not add an area")
        let added = try XCTUnwrap(model.editList.blurs.last)
        XCTAssertEqual(added.origin, .drawn)
        XCTAssertEqual(added.rect.minX, 0.2, accuracy: 1e-9)
        XCTAssertEqual(added.rect.minY, 0.75, accuracy: 1e-9)
        let detected = Array(model.editList.blurs.prefix(2))

        model.removeBlurArea(at: CGPoint(x: 150, y: 340), fitted: fitted, pixelSize: pixels)

        XCTAssertEqual(model.editList.blurs, detected, "a tap on the drawn area removed something else")
        model.removeBlurArea(at: CGPoint(x: 150, y: 340), fitted: fitted, pixelSize: pixels)
        XCTAssertEqual(model.editList.blurs, detected, "a tap on empty picture removed an area")
        model.removeBlurArea(index: 0)
        XCTAssertEqual(model.editList.blurs.count, 1)
        model.removeBlurArea(index: 9)
        XCTAssertEqual(model.editList.blurs.count, 1)
    }

    func testADragIsIgnoredWhileTheToolIsPutAwayAndTooSmallADragAddsNothing() async throws {
        let model = try await harness(detect: { _ in [] }).model

        model.addBlurArea(from: .zero, to: CGPoint(x: 200, y: 200), fitted: fitted, pixelSize: pixels)
        XCTAssertTrue(model.editList.blurs.isEmpty, "a drag added an area with Blur faces off")

        model.toggleTool(.blurFaces)
        model.addBlurArea(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 104, y: 104), fitted: fitted, pixelSize: pixels)
        XCTAssertTrue(model.editList.blurs.isEmpty, "a tiny drag added an area")

        model.addCentredBlurArea(pixelSize: pixels)
        XCTAssertEqual(model.editList.blurs.count, 1, "VoiceOver's Add blur area added nothing")
    }

    func testTheAreasStayInTheListWhenTheToolIsPutAway() async throws {
        let model = try await harness(detect: { [faces] _ in faces }).model
        model.toggleTool(.blurFaces)
        await model.detectionTask?.value

        model.toggleTool(.blurFaces)

        XCTAssertNil(model.activeTool)
        XCTAssertEqual(model.editList.blurs.count, 2, "putting the tool away discarded the areas")
        XCTAssertFalse(model.editList.isIdentity)
    }

    // MARK: AC5 at the model: Send flattens, Back discards

    func testSendHandsTheSeamTheBlurredPhotoAndNeverTheOriginal() async throws {
        let harness = try await harness(data: CameraEditFixture.encoded(width: 400, height: 300)) { [faces] _ in faces }
        let model = harness.model
        model.toggleTool(.blurFaces)
        await model.detectionTask?.value
        model.toggle(Self.recipients[0])
        let original = try XCTUnwrap(model.capture?.data)

        model.send()
        await model.sendTask?.value

        let sent = try XCTUnwrap(harness.seams.sent.first)
        XCTAssertNotEqual(sent.capture.data, original, "a blur-only list was sent as the unedited original")
        XCTAssertEqual(sent.capture.kind, .photo)
        XCTAssertEqual(model.editList.blurs.count, 2)
    }

    func testBackAfterBlurLeavesNoFileForTheCameraToKeep() async throws {
        let harness = try await harness { [faces] _ in faces }
        harness.model.toggleTool(.blurFaces)
        await harness.model.detectionTask?.value
        harness.model.addCentredBlurArea(pixelSize: pixels)
        XCTAssertEqual(captureFiles(in: harness.store).count, 1, "an edit wrote a second file")

        harness.model.back()

        XCTAssertEqual(harness.events.entries, ["back"], "Back asked or closed instead of returning to the camera")
        XCTAssertEqual(captureFiles(in: harness.store), [], "the temporary directory is not empty after Back")
        XCTAssertEqual(harness.seams.sent, [])
    }

    // MARK: Presenter and style

    func testTheBlurFacesStringsAndIdentifiers() {
        XCTAssertEqual(CameraSendPresenter.toolLabel(.blurFaces), "Blur faces")
        XCTAssertEqual(CameraSendPresenter.toolGlyph(.blurFaces), "◐")
        XCTAssertEqual(CameraEditTool.blurFaces.identifier, "camera-edit-blur-faces")
        XCTAssertEqual(CameraSendPresenter.undoStrokeLabel, "Undo stroke")
        XCTAssertEqual(CameraSendPresenter.blurItemLabel(.detected), "Face blur")
        XCTAssertEqual(CameraSendPresenter.blurItemLabel(.drawn), "Blur area")
        XCTAssertEqual(CameraSendPresenter.blurItemHint, "Double-tap to remove")
        XCTAssertEqual(CameraSendPresenter.blurCountValue(0), "No blur areas")
        XCTAssertEqual(CameraSendPresenter.blurCountValue(1), "1 blur area")
        XCTAssertEqual(CameraSendPresenter.blurCountValue(2), "2 blur areas")
        XCTAssertEqual(CameraSendPresenter.addBlurAreaLabel, "Add blur area")
    }

    func testTheOutlineValuesAreTheDesignsTokens() {
        XCTAssertEqual(CameraSendStyle.blurOutlineWidth, 1.5)
        XCTAssertEqual(CameraSendStyle.blurOutlineOffset, 4)
        XCTAssertEqual(CameraSendStyle.blurOutline, MsgrColor.cameraBlurOutline)
        XCTAssertEqual(CameraSendStyle.blurItemMinTarget, 44)
        XCTAssertEqual(CameraSendStyle.blurOutlineDash.count, 2)
        XCTAssertEqual(CameraSendStyle.blurStatusFill, MsgrColor.cameraChip)
        XCTAssertEqual(CameraSendStyle.blurStatusInk, MsgrColor.cameraInk)
    }
}
