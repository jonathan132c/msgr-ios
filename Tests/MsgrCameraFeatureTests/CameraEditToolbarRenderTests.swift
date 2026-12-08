import AppKit
import Foundation
@testable import MsgrCameraFeature
import MsgrDesign
import SwiftUI
import XCTest

/// MSGR-31.16-IOS AC4, the clause a UI test cannot read: Crop and rotate is DRAWN white with dark ink while active and
/// as the dark chip with white ink otherwise. The toolbar is hosted on the camera's dark stage and sampled — the
/// button's fill at its left edge (clear of the glyph) and the darkest / brightest ink inside it.
@MainActor
final class CameraEditToolbarRenderTests: XCTestCase {
    private var base: URL?
    private var windows: [NSWindow] = []

    override func setUp() async throws {
        base = try makeTemporaryBase()
    }

    override func tearDown() async throws {
        windows.forEach { $0.close() }
        windows = []
        if let base {
            try? FileManager.default.removeItem(at: base)
        }
    }

    private func model() throws -> CameraSendModel {
        let store = try CameraCaptureStore(base: XCTUnwrap(base))
        return try CameraSendModel(
            destination: .chatList,
            capture: store.write(CameraEditFixture.encoded(width: 30, height: 40)),
            seams: CameraSendSeams(recipients: { [] }, send: { _ in CameraSendResult() }, hdDefault: { false }),
            store: store, onBack: {}, onClose: {}, onSend: {}
        )
    }

    /// The toolbar drawn on the dark stage, as a bitmap of exactly one 44 pt button.
    private func draw(_ model: CameraSendModel) throws -> NSBitmapImageRep {
        let size = CGSize(width: CameraSendStyle.editButtonSize, height: CameraSendStyle.editButtonSize)
        let host = NSHostingView(rootView: CameraEditToolbar(model: model).background(CameraStyle.background))
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        windows.append(window)
        window.contentView = host
        host.frame = CGRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        host.display()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds), "the toolbar did not draw")
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return bitmap
    }

    /// What a drawn button reads as: its fill's brightness (0…1) at the left edge's middle, clear of the glyph, and the
    /// darkest and brightest pixel around its centre (the glyph's ink against the fill).
    private struct Sample {
        let fill: CGFloat
        let darkest: CGFloat
        let brightest: CGFloat
    }

    private func sample(_ bitmap: NSBitmapImageRep) throws -> Sample {
        let width = bitmap.pixelsWide
        let height = bitmap.pixelsHigh
        func brightness(_ x: Int, _ y: Int) -> CGFloat {
            guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return -1 }
            return (color.redComponent + color.greenComponent + color.blueComponent) / 3
        }
        let fill = brightness(width / 10, height / 2)
        var darkest: CGFloat = 1
        var brightest: CGFloat = 0
        for y in stride(from: height / 4, to: height * 3 / 4, by: 1) {
            for x in stride(from: width / 4, to: width * 3 / 4, by: 1) {
                let value = brightness(x, y)
                darkest = min(darkest, value)
                brightest = max(brightest, value)
            }
        }
        XCTAssertGreaterThanOrEqual(fill, 0, "the fill could not be read")
        return Sample(fill: fill, darkest: darkest, brightest: brightest)
    }

    func testActiveCropAndRotateIsDrawnWhiteWithDarkInk() throws {
        let model = try model()
        model.toggleTool(.cropRotate)

        let active = try sample(draw(model))

        XCTAssertGreaterThan(active.fill, 0.85, "the active tool is not drawn white (\(active.fill))")
        XCTAssertLessThan(active.darkest, 0.3, "the active tool's glyph is not dark ink (\(active.darkest))")
    }

    func testInactiveCropAndRotateIsDrawnAsTheDarkChipWithWhiteInk() throws {
        let inactive = try sample(draw(model()))

        XCTAssertLessThan(inactive.fill, 0.2, "the inactive tool is not the dark chip (\(inactive.fill))")
        XCTAssertGreaterThan(inactive.brightest, 0.7, "the inactive tool's glyph is not white (\(inactive.brightest))")
    }
}
