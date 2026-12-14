import CoreGraphics
import Foundation
@testable import MsgrCameraFeature
import XCTest

/// MSGR-31.8-IOS: Send while Blur faces' detector runs, and the status line that says what it is doing. Send stays
/// disabled until detection has finished (or failed), so a photo is never sent before its faces' areas exist. Every
/// wait is on an effect's own signal (the detection task, a gate the test opens), never a sleep.
@MainActor
final class CameraSendModelBlurDetectionTests: XCTestCase {
    private var base: URL?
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

    /// A started review over a 400 × 300 photo whose face detector is `detect`, and the seams that record its sends.
    private func harness(
        detect: @escaping @Sendable (Data) async throws -> [CGRect]
    ) async throws -> (model: CameraSendModel, seams: RecordingSendSeams) {
        let store = try CameraCaptureStore(base: XCTUnwrap(base))
        let capture = try store.write(CameraEditFixture.encoded(width: 400, height: 300), kind: .photo)
        let recording = RecordingSendSeams(recipients: Self.recipients)
        let plain = recording.seams
        let seams = CameraSendSeams(
            recipients: plain.recipients, send: plain.send, hdDefault: plain.hdDefault, detectFaces: detect
        )
        let model = CameraSendModel(
            destination: .chatList, capture: capture, seams: seams, store: store,
            onBack: { store.discard(capture) }, onClose: {}, onSend: {}
        )
        await model.start()
        return (model, recording)
    }

    func testSendIsRefusedWhileTheDetectorRunsSoNoFaceIsSentUnblurred() async throws {
        let gate = DetectionGate()
        let (model, seams) = try await harness { [faces] _ in
            await gate.wait()
            return faces
        }
        model.toggle(Self.recipients[0])
        XCTAssertTrue(model.canSend)

        model.toggleTool(.blurFaces)
        XCTAssertEqual(model.faceDetection, .detecting)
        XCTAssertFalse(model.canSend, "Send stayed enabled while the faces were still being found")
        model.send()
        XCTAssertNil(model.sendTask, "a Send during detection started a send without the face blurs")
        XCTAssertFalse(model.isSending)

        gate.open()
        await model.detectionTask?.value
        XCTAssertTrue(model.canSend, "Send stayed disabled after detection finished")
        model.send()
        await model.sendTask?.value
        XCTAssertEqual(seams.sent.count, 1)
        XCTAssertEqual(model.editList.blurs.count, 2)
    }

    func testSendIsEnabledAgainAfterAFailedDetection() async throws {
        let gate = DetectionGate()
        let model = try await harness { _ in
            await gate.wait()
            throw CameraFaceDetectionError.detectionFailed
        }.model
        model.toggle(Self.recipients[0])

        model.toggleTool(.blurFaces)
        XCTAssertFalse(model.canSend)
        gate.open()
        await model.detectionTask?.value

        XCTAssertEqual(model.faceDetection, .failed)
        XCTAssertTrue(model.canSend, "a failed detection left Send disabled for good")
    }

    func testOnlySmallFacesStillFinishWithTheirCountNotNoFacesFound() async throws {
        let small = [
            CGRect(x: 0.2, y: 0.4, width: 0.02, height: 0.03),
            CGRect(x: 0.7, y: 0.4, width: 0.03, height: 0.02),
        ]
        let model = try await harness { _ in small }.model

        model.toggleTool(.blurFaces)
        await model.detectionTask?.value

        XCTAssertEqual(model.faceDetection, .finished(count: 2), "small faces read as \"No faces found\"")
        XCTAssertEqual(model.editList.blurs.count, 2)
    }

    func testTheDetectionStatusReadsEachState() {
        XCTAssertNil(CameraSendPresenter.faceDetectionStatus(.idle))
        XCTAssertEqual(CameraSendPresenter.faceDetectionStatus(.detecting), "Finding faces…")
        XCTAssertEqual(CameraSendPresenter.faceDetectionStatus(.finished(count: 0)), "No faces found. Drag to blur.")
        XCTAssertNil(CameraSendPresenter.faceDetectionStatus(.finished(count: 2)))
        XCTAssertEqual(
            CameraSendPresenter.faceDetectionStatus(.failed), "Couldn't find faces. Drag to blur."
        )
    }
}
