import AppKit
import Foundation
@testable import MsgrCameraFeature
import SwiftUI
import XCTest

/// MSGR-11.238-IOS: a stroke just finished must not blink away when Draw is turned off — by its own toggle or by
/// switching to Crop and rotate — before the preview's render shows it. The photo is hosted at exactly 300 × 200 pt
/// over the quadrant picture (red top-left, blue bottom-left) and sampled while the test body still holds the main
/// actor, so the `.task(id:)` render has not landed (`rendered` is nil): the committed stroke can only be on screen as
/// live ink. The measured colour is the evidence — never the presence of an element.
@MainActor
final class CameraEditedPhotoLiveInkTests: XCTestCase {
    private static let size = CGSize(width: 300, height: 200)
    /// `--ink-purple` (#D8B4F5) as 8-bit red, green, blue: the pen colour the stroke is drawn with.
    private static let ink = [216, 180, 245]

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
            capture: store.write(CameraEditFixture.encoded(width: 300, height: 200)),
            seams: CameraSendSeams(recipients: { [] }, send: { _ in CameraSendResult() }, hdDefault: { false }),
            store: store, onBack: {}, onClose: {}, onSend: {}
        )
    }

    /// One thick ink-purple stroke along y = 50 pt, committed through the production path with Draw active.
    private func commitStroke(on model: CameraSendModel) {
        model.toggleTool(.draw)
        model.setPenWidth(.thick)
        model.setPenColor(.inkPurple)
        let fitted = CameraEditList.fittedRect(content: Self.size, in: CGRect(origin: .zero, size: Self.size))
        for x in [30, 150, 270] {
            model.continueStroke(at: CGPoint(x: x, y: 50), fitted: fitted, pixelSize: Self.size)
        }
        model.endStroke(fitted: fitted, pixelSize: Self.size)
    }

    /// The photo drawn at 300 × 200 pt, as a bitmap, in the state `model` is in now.
    private func draw(_ model: CameraSendModel) throws -> NSBitmapImageRep {
        let image = try CameraEditFixture.image(width: 300, height: 200)
        let host = NSHostingView(rootView: CameraEditedPhoto(model: model, image: image))
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: Self.size), styleMask: [.borderless], backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        windows.append(window)
        window.contentView = host
        host.frame = CGRect(origin: .zero, size: Self.size)
        host.layoutSubtreeIfNeeded()
        host.display()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds), "the photo did not draw")
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return bitmap
    }

    /// The 8-bit device-RGB colour at (`x`, `y`) points (origin top-left), scaled to the bitmap's pixels — the space
    /// `CameraEditToolbarRenderTests` reads, where the picture's pure red and blue read as pure.
    private func pixel(_ bitmap: NSBitmapImageRep, x: CGFloat, y: CGFloat) throws -> [Int] {
        let scale = CGFloat(bitmap.pixelsWide) / Self.size.width
        let color = try XCTUnwrap(
            bitmap.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.deviceRGB),
            "the pixel could not be read"
        )
        return [color.redComponent, color.greenComponent, color.blueComponent].map { Int(($0 * 255).rounded()) }
    }

    private func isInk(_ pixel: [Int]) -> Bool {
        zip(pixel, Self.ink).allSatisfy { abs($0 - $1) < 40 }
    }

    /// The window's colour management shifts the picture's pure red to about (241, 75, 45), so these read a hue, not
    /// the fixture's exact bytes: red is red-dominant and blue is blue-dominant, and ink is neither.
    private func isRed(_ pixel: [Int]) -> Bool {
        pixel[0] > 190 && pixel[1] < 110 && pixel[2] < 90
    }

    private func isBlue(_ pixel: [Int]) -> Bool {
        pixel[0] < 90 && pixel[1] < 110 && pixel[2] > 190
    }

    func testACommittedStrokeStaysDrawnWhenDrawIsTurnedOffBeforeItsRenderLands() throws {
        let model = try model()
        commitStroke(on: model)
        model.toggleTool(.draw)
        XCTAssertNil(model.activeTool)

        let bitmap = try draw(model)

        let onStroke = try pixel(bitmap, x: 75, y: 50)
        XCTAssertTrue(isInk(onStroke), "the stroke blinked away when Draw was turned off (reads \(onStroke))")
    }

    func testACommittedStrokeStaysDrawnWhenSwitchingFromDrawToCropAndRotate() throws {
        let model = try model()
        commitStroke(on: model)
        model.toggleTool(.cropRotate)
        XCTAssertTrue(model.isActive(.cropRotate))
        XCTAssertFalse(model.isActive(.draw))

        let bitmap = try draw(model)

        let onStroke = try pixel(bitmap, x: 75, y: 50)
        XCTAssertTrue(isInk(onStroke), "the stroke blinked away on the switch to Crop and rotate (reads \(onStroke))")
    }

    func testOffThePathThePhotoIsUnchanged() throws {
        let model = try model()
        commitStroke(on: model)
        model.toggleTool(.draw)

        let bitmap = try draw(model)

        let offPath = try pixel(bitmap, x: 75, y: 150)
        XCTAssertTrue(isBlue(offPath), "the photo off the stroke's path changed (reads \(offPath))")
    }

    func testAStrokeLessPhotoWithDrawOffDrawsNoInk() throws {
        let model = try model()
        XCTAssertNil(model.activeTool)

        let bitmap = try draw(model)

        let where50 = try pixel(bitmap, x: 75, y: 50)
        XCTAssertTrue(isRed(where50), "ink appeared on a photo with no stroke (reads \(where50))")
    }
}
