import AVFoundation
import CoreGraphics
import Foundation
@testable import MsgrCameraFeature
import MsgrDesign
import XCTest

/// MSGR-31.18-IOS AC2, over the video composition: the clip's text is burned in by an `AVVideoComposition` (its render
/// size the clip's shown size, applied by a re-encoding export — a passthrough cannot apply one), so EVERY frame of
/// the burned clip carries the text's white ink where the item sits and none elsewhere, upright on a portrait clip,
/// at the recorded size; the burned clip is a new protected file in the capture store, and a clip that cannot be
/// burned leaves nothing behind. The fixture is a solid grey (luma 64) clip, so luma above 164 is the text.
final class CameraVideoBurnerTests: XCTestCase {
    private var base: URL?
    private static let ink: UInt8 = CameraClipFixture.shade + 100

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

    private func clip(transform: CGAffineTransform = .identity) async throws -> (CameraCaptureStore, CameraCapture) {
        let base = try XCTUnwrap(base)
        let store = CameraCaptureStore(base: base)
        let data = try await CameraClipFixture.clip(in: base, transform: transform)
        return try (store, store.write(data, kind: .video))
    }

    /// Where `item`'s glyphs should land on a frame of `size`, with a margin for the encoder's soft edges.
    private func textBox(_ item: CameraTextItem, size: CGSize) -> CGRect {
        CameraTextFixture.glyphBox(
            item.text, size: CameraTextLayout.fontSize(for: item, pictureSize: size),
            center: CameraTextLayout.pixelCenter(for: item, pictureSize: size)
        ).insetBy(dx: -4, dy: -4)
    }

    // MARK: Via AVVideoComposition

    func testTheBurnIsAVideoCompositionAtTheClipsShownSizeAppliedByAReEncodingExport() async throws {
        let (_, capture) = try await clip()
        let asset = AVURLAsset(url: capture.fileURL, options: [AVURLAssetOverrideMIMETypeKey: "video/quicktime"])
        let overlay = try CameraTextRenderer.overlay(
            [CameraTextItem(id: 0, text: "HELLO")], size: CGSize(width: 320, height: 240),
            ink: CameraSendStyle.textInkCG
        )

        let composition = try await CameraVideoBurner.composition(for: asset, overlay: overlay)
        let destination = try XCTUnwrap(base).appendingPathComponent("out.mov")
        let session = try XCTUnwrap(
            CameraVideoBurner.exportSession(for: asset, videoComposition: composition, to: destination)
        )

        XCTAssertEqual(composition.renderSize, CGSize(width: 320, height: 240))
        XCTAssertNotNil(session.videoComposition, "the export does not apply the composition")
        XCTAssertNotEqual(session.presetName, AVAssetExportPresetPassthrough, "a passthrough cannot burn anything in")
        XCTAssertEqual(session.metadata?.count ?? 0, 0, "the export writes metadata")
        XCTAssertNotNil(session.metadataItemFilter)
    }

    // MARK: The frames

    func testEveryFrameOfTheBurnedClipCarriesTheTextWhereItSits() async throws {
        let (store, capture) = try await clip()
        let item = CameraTextItem(id: 0, text: "HELLO", center: CGPoint(x: 0.5, y: 0.6), scale: 2)
        let size = CGSize(width: 320, height: 240)
        let box = textBox(item, size: size)
        let control = CGRect(x: 0, y: 0, width: 320, height: 60)
        let source = try await LumaMap(CameraClipFixture.frame(of: capture.fileURL, at: 0))
        XCTAssertEqual(source.count(above: Self.ink, in: box), 0, "the source clip already has ink there")

        let burned = try await CameraVideoBurner.burn(capture, texts: [item], store: store)
        defer { store.endSending(burned) }

        for seconds in [0.0, 0.1, 0.2] {
            let frame = try await LumaMap(CameraClipFixture.frame(of: burned.fileURL, at: seconds))
            XCTAssertGreaterThan(frame.count(above: Self.ink, in: box), 200, "frame at \(seconds) s has no text")
            XCTAssertEqual(frame.count(above: Self.ink, in: control), 0, "frame at \(seconds) s has ink elsewhere")
            let ink = try XCTUnwrap(frame.inkBox(above: Self.ink), "frame at \(seconds) s has no ink")
            XCTAssertTrue(box.contains(ink), "frame at \(seconds) s: the ink \(ink) is outside the text's box \(box)")
        }
    }

    func testAPortraitClipGetsUprightTextAtTheSameShareOfTheFrame() async throws {
        let (store, capture) = try await clip(transform: CameraClipFixture.portrait(height: 240))
        let shown = await CameraVideoBurner.displaySize(of: capture.fileURL)
        XCTAssertEqual(shown, CGSize(width: 240, height: 320), "the fixture is not a portrait clip")
        let item = CameraTextItem(id: 0, text: "HELLO", center: CGPoint(x: 0.5, y: 0.3))

        let burned = try await CameraVideoBurner.burn(capture, texts: [item], store: store)
        defer { store.endSending(burned) }

        let frame = try await CameraClipFixture.frame(of: burned.fileURL, at: 0.1)
        XCTAssertEqual(frame.width, 240)
        XCTAssertEqual(frame.height, 320)
        let ink = try XCTUnwrap(LumaMap(frame).inkBox(above: Self.ink), "the portrait clip has no text")
        XCTAssertGreaterThan(ink.width, ink.height, "\"HELLO\" is not upright (\(ink))")
        XCTAssertEqual(ink.midX, 120, accuracy: 6, "the text is not centred across the portrait frame")
        XCTAssertLessThan(ink.midY, 160, "the text is not in the frame's upper half, where it was placed")
    }

    func testTheBurnedClipKeepsTheRecordedSizeAndIsANewProtectedFileInTheStore() async throws {
        let (store, capture) = try await clip()
        let original = try Data(contentsOf: capture.fileURL)

        let burned = try await CameraVideoBurner.burn(capture, texts: [CameraTextItem(id: 0, text: "Hi")], store: store)

        let shown = await CameraVideoBurner.displaySize(of: burned.fileURL)
        XCTAssertEqual(shown, CGSize(width: 320, height: 240), "the burn changed the recorded size")
        XCTAssertNotEqual(burned.fileURL, capture.fileURL)
        XCTAssertEqual(
            burned.fileURL.deletingLastPathComponent().standardizedFileURL, store.directory.standardizedFileURL
        )
        XCTAssertEqual(burned.kind, capture.kind)
        XCTAssertEqual(try Data(contentsOf: capture.fileURL), original, "the capture's file was rewritten")
        let values = try burned.fileURL.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(values.isExcludedFromBackup, true, "the burned clip is backed up")
        store.discardAll()
        XCTAssertTrue(FileManager.default.fileExists(atPath: burned.fileURL.path), "a close sweep deleted it mid-send")
        store.endSending(burned)
    }

    func testBytesThatAreNotAMovieFailTheBurnAndLeaveNothingBehind() async throws {
        let store = try CameraCaptureStore(base: XCTUnwrap(base))
        let capture = try store.write(Data("not a movie".utf8), kind: .video)

        do {
            _ = try await CameraVideoBurner.burn(capture, texts: [CameraTextItem(id: 0, text: "Hi")], store: store)
            XCTFail("a non-movie was burned")
        } catch {
            XCTAssertEqual(error, .videoBurnFailed)
        }

        XCTAssertEqual(captureFiles(in: store), [capture.fileURL.lastPathComponent], "the failed burn left a file")
        let shown = await CameraVideoBurner.displaySize(of: capture.fileURL)
        XCTAssertNil(shown)
    }
}
