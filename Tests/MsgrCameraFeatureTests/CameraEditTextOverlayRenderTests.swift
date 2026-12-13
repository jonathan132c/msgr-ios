import AppKit
import Foundation
@testable import MsgrCameraFeature
import MsgrDesign
import SwiftUI
import XCTest

/// MSGR-31.18-IOS: the review's live text preview is DRAWN where Send will put the text — the item's white ink sits
/// at its unit centre of the fitted picture, for a photo and over a clip — and Add text's panel keeps its field and
/// Done at the 44 pt minimum. Hosted on the camera's dark stage and read back as a bitmap.
@MainActor
final class CameraEditTextOverlayRenderTests: XCTestCase {
    private var base: URL?
    private var windows: [NSWindow] = []
    private static let stage = CGSize(width: 390, height: 300)

    override func setUp() async throws {
        base = try makeTemporaryBase()
        guard CameraTextFixture.registerDisplayFont() else {
            XCTFail("\(MsgrFont.displayBold) is not registered from App/Fonts")
            return
        }
    }

    override func tearDown() async throws {
        windows.forEach { $0.close() }
        windows = []
        if let base {
            try? FileManager.default.removeItem(at: base)
        }
    }

    private func model(kind: CameraCaptureKind) throws -> CameraSendModel {
        let store = try CameraCaptureStore(base: XCTUnwrap(base))
        return try CameraSendModel(
            destination: .chatList,
            capture: store.write(CameraEditFixture.encoded(width: 30, height: 40), kind: kind),
            seams: CameraSendSeams(recipients: { [] }, send: { _ in CameraSendResult() }, hdDefault: { false }),
            store: store, onBack: {}, onClose: {}, onSend: {}
        )
    }

    private func host(_ view: some View, size: CGSize) -> NSHostingView<AnyView> {
        let host = NSHostingView(rootView: AnyView(view))
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        windows.append(window)
        window.contentView = host
        host.frame = CGRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        return host
    }

    /// The bounding box (in points, origin top-left) of the near-white pixels `view` draws on the dark stage.
    private func inkBox(_ view: some View) throws -> CGRect? {
        let host = host(
            view.frame(width: Self.stage.width, height: Self.stage.height)
                .background(CameraStyle.background),
            size: Self.stage
        )
        host.display()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds), "nothing drew")
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / Self.stage.width
        var box: CGRect?
        for y in 0 ..< bitmap.pixelsHigh {
            for x in 0 ..< bitmap.pixelsWide {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                      (color.redComponent + color.greenComponent + color.blueComponent) / 3 > 0.7
                else { continue }
                let pixel = CGRect(x: CGFloat(x) / scale, y: CGFloat(y) / scale, width: 1 / scale, height: 1 / scale)
                box = box.map { $0.union(pixel) } ?? pixel
            }
        }
        return box
    }

    func testAPhotosTextIsDrawnAtItsCentreOfTheFittedPicture() throws {
        let model = try model(kind: .photo)
        model.toggleTool(.addText)
        model.textDraft = "Hi"
        model.commitText()
        let id = try XCTUnwrap(model.editList.texts.first?.id)
        model.moveText(id: id, to: CGPoint(x: 0.25, y: 0.7))
        let fitted = CGRect(x: 0, y: 0, width: 390, height: 300)

        let ink = try XCTUnwrap(inkBox(CameraEditTextOverlay(model: model, fitted: fitted)), "the text is not drawn")

        XCTAssertEqual(ink.midX, 97.5, accuracy: 6, "the preview's text is not a quarter across (\(ink))")
        XCTAssertEqual(ink.midY, 210, accuracy: 8, "the preview's text is not 70 % down (\(ink))")
        XCTAssertLessThan(ink.height, 40, "the preview's text is not near the 32 pt base size (\(ink))")
    }

    /// MSGR-11.260-IOS: only the item's centre is clamped, so text near an edge or scaled up overhangs the picture;
    /// Send's flatten and burn cut that overhang, so the preview must not show it either.
    func testTextOverhangingThePictureIsClippedToIt() throws {
        let model = try model(kind: .photo)
        model.toggleTool(.addText)
        model.textDraft = "Hi"
        model.commitText()
        let id = try XCTUnwrap(model.editList.texts.first?.id)
        model.moveText(id: id, to: CGPoint(x: 1, y: 0.5))
        model.scaleText(id: id, to: 2)
        let fitted = CGRect(x: 95, y: 0, width: 200, height: 300)

        let ink = try XCTUnwrap(inkBox(CameraEditTextOverlay(model: model, fitted: fitted)), "the text is not drawn")

        XCTAssertLessThan(ink.minX, fitted.maxX, "the half of the text inside the picture is not drawn (\(ink))")
        XCTAssertLessThanOrEqual(ink.maxX, fitted.maxX + 0.5, "the preview shows text Send cuts off (\(ink))")
        XCTAssertGreaterThanOrEqual(ink.minX, fitted.minX - 0.5, "the preview draws left of the picture (\(ink))")
    }

    func testAClipsTextIsDrawnOverTheWholeAreaUntilItsSizeIsKnown() throws {
        let model = try model(kind: .video)
        model.toggleTool(.addText)
        model.textDraft = "Hi"
        model.commitText()

        let url = try XCTUnwrap(model.capture).fileURL
        let ink = try XCTUnwrap(
            inkBox(CameraVideoTextOverlay(model: model, url: url)), "the clip's text is not drawn"
        )

        XCTAssertEqual(ink.midX, Self.stage.width / 2, accuracy: 6)
        XCTAssertEqual(ink.midY, Self.stage.height / 2, accuracy: 8)
    }

    func testThePanelsFieldAndDoneMeetTheMinimumHeight() throws {
        let model = try model(kind: .photo)
        model.toggleTool(.addText)

        let size = host(CameraEditTextPanel(model: model), size: CGSize(width: 366, height: 60)).fittingSize

        XCTAssertGreaterThanOrEqual(size.height, MsgrMetric.minHitTarget - 0.001)
    }
}
