import Foundation
import ImageIO
@testable import MsgrCameraFeature
import UniformTypeIdentifiers
import XCTest

@MainActor
final class CameraPhotoProgressTests: XCTestCase {
    private var photoFixture: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/gps-exif.jpg")
    }

    func testOpeningThePhotoLibraryWithoutTheCameraNeverPromptsForCameraAccess() async throws {
        let authorization = StubAuthorization(.notDetermined)
        let base = try makeTemporaryBase()
        defer { try? FileManager.default.removeItem(at: base) }
        let camera = CameraModel(
            capture: RecordingCapture(), authorization: authorization, settings: nil,
            store: CameraCaptureStore(base: base)
        )

        await camera.open(usingCamera: false)

        XCTAssertEqual(authorization.promptCount, 0)
        XCTAssertEqual(camera.permission, .notDetermined)
        XCTAssertNotNil(camera.preparePhotoImport())
        await camera.close()
    }

    func testImportShowsProgressAndClosingIgnoresTheLatePhoto() async throws {
        let base = try makeTemporaryBase()
        defer { try? FileManager.default.removeItem(at: base) }
        let store = CameraCaptureStore(base: base)
        let model = CameraModel(
            capture: RecordingCapture(),
            authorization: StubAuthorization(.authorized),
            settings: nil,
            store: store
        )
        let gate = ManualSleeper()
        await model.open()
        let selection = try XCTUnwrap(model.preparePhotoImport())
        XCTAssertNotNil(model.reviewIdentity, "Send to opens under the dismissing picker")
        XCTAssertNil(model.photoImportTask, "Provider work must wait for picker dismissal")
        model.loadPhotoImport(id: selection) {
            await gate.sleep(.zero)
            return Data([1, 2, 3])
        }
        let importPhoto = try XCTUnwrap(model.photoImportTask)
        await gate.untilSleeping()
        XCTAssertEqual(model.photoImport, .loading)
        XCTAssertNotNil(model.reviewIdentity, "Show Send to while the picker is still transferring the photo")
        XCTAssertNil(model.review)

        await model.close()
        await model.open()
        gate.elapse()
        await importPhoto.value

        XCTAssertEqual(model.photoImport, .idle)
        XCTAssertNil(model.review)
        XCTAssertEqual(captureFiles(in: store), [])

        model.loadPhotoImport(id: selection) {
            XCTFail("A late dismissal must not start loading a cancelled selection")
            return nil
        }
        XCTAssertNil(model.photoImportTask)
        let nextSelection = try XCTUnwrap(model.preparePhotoImport())
        model.loadPhotoImport(id: nextSelection) { nil }
        await model.photoImportTask?.value
        XCTAssertEqual(model.photoImport, .failed)
        XCTAssertNotNil(model.reviewIdentity, "An import failure stays on the review page")
        model.backFromReview()
        XCTAssertNil(model.reviewIdentity)
    }

    func testLoadedPhotoKeepsTheReviewAndItsRecipientSelection() async throws {
        let base = try makeTemporaryBase()
        defer { try? FileManager.default.removeItem(at: base) }
        let store = CameraCaptureStore(base: base)
        let camera = CameraModel(
            capture: RecordingCapture(), authorization: StubAuthorization(.authorized), settings: nil, store: store
        )
        let gate = ManualSleeper()
        let original = try Data(contentsOf: photoFixture)
        await camera.open()
        let selection = try XCTUnwrap(camera.preparePhotoImport())
        camera.loadPhotoImport(id: selection) {
            await gate.sleep(.zero)
            return original
        }
        await gate.untilSleeping()
        let identity = try XCTUnwrap(camera.reviewIdentity)
        let task = try XCTUnwrap(camera.photoImportTask)
        let recipient = CameraSendRecipient(id: "mara", title: "Mara")
        let model = CameraSendModel(
            destination: .chatList, capture: camera.review,
            seams: CameraSendSeams(
                recipients: { [recipient] },
                send: { _ in CameraSendResult() },
                hdDefault: { false }
            ),
            store: store, onBack: {}, onClose: {}, onSend: {}
        )
        await model.start()
        model.toggle(recipient)
        XCTAssertFalse(model.canSend)
        model.send()
        XCTAssertNil(model.sendTask)

        gate.elapse()
        await task.value
        XCTAssertEqual(camera.reviewIdentity, identity, "The arriving photo must not remount the review")
        model.capture = try XCTUnwrap(camera.review)
        XCTAssertTrue(model.isSelected(recipient))
        XCTAssertTrue(model.canSend)
    }

    func testPickedPhotoIsReadyWithGPSRemovedWithoutChangingItsPixels() async throws {
        let base = try makeTemporaryBase()
        defer { try? FileManager.default.removeItem(at: base) }
        let camera = CameraModel(
            capture: RecordingCapture(), authorization: StubAuthorization(.authorized), settings: nil,
            store: CameraCaptureStore(base: base)
        )
        let original = try Data(contentsOf: photoFixture)
        XCTAssertNotNil(try CameraEditFixture.properties(original)[kCGImagePropertyGPSDictionary])

        await camera.open()
        let selection = try XCTUnwrap(camera.preparePhotoImport())
        camera.loadPhotoImport(id: selection) { original }
        await camera.photoImportTask?.value

        let prepared = try XCTUnwrap(camera.review?.data)
        XCTAssertNil(try CameraEditFixture.properties(prepared)[kCGImagePropertyGPSDictionary])
        let before = try XCTUnwrap(CameraReviewImage.decode(original))
        let after = try XCTUnwrap(CameraReviewImage.decode(prepared))
        XCTAssertEqual(before.dataProvider?.data, after.dataProvider?.data)
    }

    func testPickedPhotoPreservesOrientationWhileRemovingGPSFromJPEGAndHEIC() async throws {
        let gps = try XCTUnwrap(
            CameraEditFixture.properties(Data(contentsOf: photoFixture))[kCGImagePropertyGPSDictionary]
        )
        let base = try makeTemporaryBase()
        defer { try? FileManager.default.removeItem(at: base) }
        let camera = CameraModel(
            capture: RecordingCapture(), authorization: StubAuthorization(.authorized), settings: nil,
            store: CameraCaptureStore(base: base)
        )
        await camera.open()
        for type in [UTType.jpeg, .heic] {
            let original = try CameraEditFixture.encoded(
                width: 64, height: 48, type: type,
                properties: [kCGImagePropertyGPSDictionary: gps, kCGImagePropertyOrientation: 6]
            )
            XCTAssertNotNil(try CameraEditFixture.properties(original)[kCGImagePropertyGPSDictionary], type.identifier)
            let selection = try XCTUnwrap(camera.preparePhotoImport())
            camera.loadPhotoImport(id: selection) { original }
            await camera.photoImportTask?.value

            let prepared = try XCTUnwrap(camera.review?.data)
            let properties = try CameraEditFixture.properties(prepared)
            XCTAssertNil(properties[kCGImagePropertyGPSDictionary], type.identifier)
            XCTAssertEqual(properties[kCGImagePropertyOrientation] as? Int, 6, type.identifier)
            camera.backFromReview()
        }
    }

    func testClosingCameraStillReportsPhotoAndVideoSends() async throws {
        for kind in [CameraCaptureKind.photo, .video] {
            try await assertSendReportsProgress(kind)
        }
    }

    private func assertSendReportsProgress(_ kind: CameraCaptureKind) async throws {
        let base = try makeTemporaryBase()
        defer { try? FileManager.default.removeItem(at: base) }
        let store = CameraCaptureStore(base: base)
        let capture = try store.write(Data([1]), kind: kind)
        let gate = ManualSleeper()
        let recipient = CameraSendRecipient(id: "mara", title: "Mara")
        var updates: [CameraMediaSendUpdate] = []
        var closed = false
        let seams = CameraSendSeams(
            recipients: { [recipient] },
            send: { _ in
                await gate.sleep(.zero)
                return CameraSendResult(chatFailed: true)
            },
            hdDefault: { false },
            mediaSendUpdate: { updates.append($0) }
        )
        let model = CameraSendModel(
            destination: .chatList, capture: capture, seams: seams, store: store,
            onBack: {}, onClose: { closed = true }, onSend: {}
        )
        await model.start()
        model.toggle(recipient)

        model.send()
        model.send()
        XCTAssertTrue(closed)
        XCTAssertEqual(updates, [.sending(kind: kind, to: "Mara")])
        await gate.untilSleeping()
        gate.elapse()
        await model.sendTask?.value
        XCTAssertEqual(updates, [.sending(kind: kind, to: "Mara"), .failed])
    }
}
