import AppKit
import Foundation
@testable import MsgrCameraFeature
import MsgrDesign
import SwiftUI
import XCTest

/// MSGR-31.16-IOS AC4 (and MSGR-31.17-IOS's Draw, MSGR-31.18-IOS's Add text), the clause a UI test cannot read: the
/// active tool is DRAWN white with dark ink and every other tool as the dark chip with white ink. The whole toolbar is
/// hosted on the camera's dark stage at its own width (one 44 pt button per tool, 6 pt apart) and each tool sampled in
/// its own slot — the button's fill at its left edge (clear of the glyph) and the darkest / brightest ink inside it.
/// MSGR-31.18-IOS: a clip's toolbar measures exactly one button.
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

    private func model(
        kind: CameraCaptureKind = .photo, detect: @escaping @Sendable (Data) async throws -> [CGRect] = { _ in [] }
    ) throws -> CameraSendModel {
        let store = try CameraCaptureStore(base: XCTUnwrap(base))
        return try CameraSendModel(
            destination: .chatList,
            capture: store.write(CameraEditFixture.encoded(width: 30, height: 40), kind: kind),
            seams: CameraSendSeams(
                recipients: { [] }, send: { _ in CameraSendResult() }, hdDefault: { false }, detectFaces: detect
            ),
            store: store, onBack: {}, onClose: {}, onSend: {}
        )
    }

    /// One tool's slot: `index` × (44 + 6) pt from the toolbar's leading edge.
    private static func slotOrigin(_ index: Int) -> CGFloat {
        CGFloat(index) * (CameraSendStyle.editButtonSize + CameraSendStyle.editGap)
    }

    /// The whole toolbar's width: every tool's button and the gaps between them.
    private static var toolbarWidth: CGFloat {
        slotOrigin(CameraEditTool.allCases.count - 1) + CameraSendStyle.editButtonSize
    }

    /// The toolbar's laid-out width (MSGR-31.18-IOS): what its buttons and gaps measure, not which views exist.
    private func measuredWidth(_ model: CameraSendModel) -> CGFloat {
        NSHostingView(rootView: CameraEditToolbar(model: model)).fittingSize.width
    }

    /// The toolbar drawn on the dark stage, as a bitmap of exactly its own size.
    private func draw(_ model: CameraSendModel) throws -> NSBitmapImageRep {
        let size = CGSize(width: Self.toolbarWidth, height: CameraSendStyle.editButtonSize)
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

    private func sample(_ bitmap: NSBitmapImageRep, tool: CameraEditTool) throws -> Sample {
        let index = try XCTUnwrap(CameraEditTool.allCases.firstIndex(of: tool))
        let scale = CGFloat(bitmap.pixelsWide) / Self.toolbarWidth
        let originX = Int((Self.slotOrigin(index) * scale).rounded())
        let width = Int((CameraSendStyle.editButtonSize * scale).rounded())
        let height = bitmap.pixelsHigh
        func brightness(_ x: Int, _ y: Int) -> CGFloat {
            guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return -1 }
            return (color.redComponent + color.greenComponent + color.blueComponent) / 3
        }
        let fill = brightness(originX + width / 10, height / 2)
        var darkest: CGFloat = 1
        var brightest: CGFloat = 0
        for y in stride(from: height / 4, to: height * 3 / 4, by: 1) {
            for x in stride(from: originX + width / 4, to: originX + width * 3 / 4, by: 1) {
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

        let active = try sample(draw(model), tool: .cropRotate)

        XCTAssertGreaterThan(active.fill, 0.85, "the active tool is not drawn white (\(active.fill))")
        XCTAssertLessThan(active.darkest, 0.3, "the active tool's glyph is not dark ink (\(active.darkest))")
    }

    func testInactiveCropAndRotateIsDrawnAsTheDarkChipWithWhiteInk() throws {
        let inactive = try sample(draw(model()), tool: .cropRotate)

        XCTAssertLessThan(inactive.fill, 0.2, "the inactive tool is not the dark chip (\(inactive.fill))")
        XCTAssertGreaterThan(inactive.brightest, 0.7, "the inactive tool's glyph is not white (\(inactive.brightest))")
    }

    /// MSGR-31.17-IOS: Draw active is white with dark ink, and Crop and rotate beside it is drawn inactive.
    func testActiveDrawIsDrawnWhiteWithDarkInk() throws {
        let model = try model()
        model.toggleTool(.draw)
        let bitmap = try draw(model)

        let active = try sample(bitmap, tool: .draw)
        let other = try sample(bitmap, tool: .cropRotate)

        XCTAssertGreaterThan(active.fill, 0.85, "the active Draw is not drawn white (\(active.fill))")
        XCTAssertLessThan(active.darkest, 0.3, "the active Draw's glyph is not dark ink (\(active.darkest))")
        XCTAssertLessThan(other.fill, 0.2, "Crop and rotate is drawn active beside Draw (\(other.fill))")
    }

    func testInactiveDrawIsDrawnAsTheDarkChipWithWhiteInk() throws {
        let inactive = try sample(draw(model()), tool: .draw)

        XCTAssertLessThan(inactive.fill, 0.2, "the inactive Draw is not the dark chip (\(inactive.fill))")
        XCTAssertGreaterThan(inactive.brightest, 0.7, "the inactive Draw's glyph is not white (\(inactive.brightest))")
    }

    // MARK: MSGR-31.18-IOS: Add text

    func testActiveAddTextIsDrawnWhiteWithDarkInkAndInactiveAsTheDarkChip() throws {
        let model = try model()
        let inactive = try sample(draw(model), tool: .addText)
        model.toggleTool(.addText)
        let bitmap = try draw(model)

        let active = try sample(bitmap, tool: .addText)
        let other = try sample(bitmap, tool: .draw)

        XCTAssertLessThan(inactive.fill, 0.2, "inactive Add text is not the dark chip (\(inactive.fill))")
        XCTAssertGreaterThan(inactive.brightest, 0.7, "inactive Add text's glyph is not white (\(inactive.brightest))")
        XCTAssertGreaterThan(active.fill, 0.85, "active Add text is not drawn white (\(active.fill))")
        XCTAssertLessThan(active.darkest, 0.3, "active Add text's glyph is not dark ink (\(active.darkest))")
        XCTAssertLessThan(other.fill, 0.2, "Draw is drawn active beside Add text (\(other.fill))")
    }

    // MARK: MSGR-31.8-IOS: Blur faces

    func testActiveBlurFacesIsDrawnWhiteWithDarkInkAndInactiveAsTheDarkChip() throws {
        let model = try model(detect: { _ in [] })
        let inactive = try sample(draw(model), tool: .blurFaces)
        model.toggleTool(.blurFaces)
        let bitmap = try draw(model)

        let active = try sample(bitmap, tool: .blurFaces)
        let other = try sample(bitmap, tool: .addText)

        XCTAssertLessThan(inactive.fill, 0.2, "inactive Blur faces is not the dark chip (\(inactive.fill))")
        XCTAssertGreaterThan(inactive.brightest, 0.7, "inactive Blur faces' glyph is not white (\(inactive.brightest))")
        XCTAssertGreaterThan(active.fill, 0.85, "active Blur faces is not drawn white (\(active.fill))")
        XCTAssertLessThan(active.darkest, 0.3, "active Blur faces' glyph is not dark ink (\(active.darkest))")
        XCTAssertLessThan(other.fill, 0.2, "Add text is drawn active beside Blur faces (\(other.fill))")
    }

    /// The toolbar has one slot per tool: four 44 pt buttons and three 6 pt gaps.
    func testAPhotosToolbarHoldsTheFourToolsOnOneChip() {
        XCTAssertEqual(CameraEditTool.allCases.count, 4)
        XCTAssertEqual(Self.toolbarWidth, 4 * 44 + 3 * 6)
    }

    /// A clip's toolbar lays out ONE 44 pt button (Add text); a photo's one per tool, 6 pt apart.
    func testAClipsToolbarMeasuresOneButtonAndAPhotosEveryTool() throws {
        let side = CameraSendStyle.editButtonSize

        XCTAssertEqual(
            try measuredWidth(model(kind: .video)),
            side,
            accuracy: 0.5,
            "a clip's toolbar is not one button"
        )
        XCTAssertEqual(try measuredWidth(model()), Self.toolbarWidth, accuracy: 0.5)
    }
}
