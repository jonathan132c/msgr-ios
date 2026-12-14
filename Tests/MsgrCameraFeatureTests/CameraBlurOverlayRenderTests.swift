import AppKit
import Foundation
@testable import MsgrCameraFeature
import SwiftUI
import XCTest

/// MSGR-31.8-IOS AC3, the clause a UI test cannot read: each detected area is shown with a DASHED outline. The overlay
/// is hosted over the camera's black stage at exactly 300 × 400 pt (a 30 × 40 capture) and sampled along the outline's
/// ellipse: a dashed line alternates between the outline's white and the stage, a solid one never does; it sits the
/// artboard's 4 pt outside the area, and with Blur faces put away the photo draws no outline at all.
@MainActor
final class CameraBlurOverlayRenderTests: XCTestCase {
    private static let size = CGSize(width: 300, height: 400)
    private let pixels = CGSize(width: 30, height: 40)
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

    private func model(_ areas: [CameraBlurArea]) throws -> CameraSendModel {
        let store = try CameraCaptureStore(base: XCTUnwrap(base))
        let model = try CameraSendModel(
            destination: .chatList,
            capture: store.write(CameraEditFixture.encoded(width: 30, height: 40)),
            seams: CameraSendSeams(
                recipients: { [] }, send: { _ in CameraSendResult() }, hdDefault: { false },
                detectFaces: { _ in [] }
            ),
            store: store, onBack: {}, onClose: {}, onSend: {}
        )
        areas.forEach { model.editList.addBlurArea($0) }
        return model
    }

    private func bitmap(of view: some View) throws -> NSBitmapImageRep {
        let host = NSHostingView(rootView: view)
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
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds), "the view did not draw")
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return bitmap
    }

    private func brightness(_ bitmap: NSBitmapImageRep, x: CGFloat, y: CGFloat) -> CGFloat {
        let scale = CGFloat(bitmap.pixelsWide) / Self.size.width
        guard let color = bitmap.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.deviceRGB) else {
            return -1
        }
        return (color.redComponent + color.greenComponent + color.blueComponent) / 3
    }

    private let area = CameraBlurArea(rect: CGRect(x: 0.25, y: 0.3, width: 0.5, height: 0.3), origin: .detected)

    /// The overlay over black, the way the photo mounts it.
    private func overlay(_ model: CameraSendModel) throws -> NSBitmapImageRep {
        let fitted = CGRect(origin: .zero, size: Self.size)
        return try bitmap(of: CameraBlurOverlay(model: model, fitted: fitted, pixelSize: pixels)
            .frame(width: Self.size.width, height: Self.size.height)
            .background(Color.black))
    }

    /// Samples of the ellipse of half axes (`radiusX`, `radiusY`) around the area's centre (150, 180): whether each is
    /// lit (the outline's white against black).
    private func samples(
        _ bitmap: NSBitmapImageRep, radiusX: CGFloat, radiusY: CGFloat, count: Int = 720
    ) -> [Bool] {
        (0 ..< count).map { step in
            let angle = 2 * CGFloat.pi * CGFloat(step) / CGFloat(count)
            return brightness(bitmap, x: 150 + radiusX * cos(angle), y: 180 + radiusY * sin(angle)) > 0.3
        }
    }

    func testTheOutlineIsDashedNotSolid() throws {
        let bitmap = try overlay(model([area]))

        // The area is 150 × 120 pt; its outline sits 4 pt outside: half axes 79 and 64.
        let ring = samples(bitmap, radiusX: 79, radiusY: 64)

        let lit = ring.filter(\.self).count
        let transitions = zip(ring, ring.dropFirst() + ring.prefix(1)).filter { $0 != $1 }.count
        XCTAssertGreaterThan(lit, ring.count / 5, "no outline is drawn on the area's ellipse (\(lit) lit samples)")
        XCTAssertLessThan(lit, ring.count * 9 / 10, "the outline is solid, not dashed (\(lit) lit samples)")
        XCTAssertGreaterThanOrEqual(transitions, 20, "the outline does not alternate dash and gap (\(transitions))")
    }

    func testTheOutlineSitsFourPointsOutsideTheArea() throws {
        let bitmap = try overlay(model([area]))

        let outside = samples(bitmap, radiusX: 79, radiusY: 64).filter(\.self).count
        let onTheArea = samples(bitmap, radiusX: 75, radiusY: 60).filter(\.self).count
        let farOutside = samples(bitmap, radiusX: 90, radiusY: 75).filter(\.self).count

        XCTAssertGreaterThan(outside, 100, "no outline 4 pt outside the area")
        XCTAssertEqual(onTheArea, 0, "the outline is drawn on the area's own edge, not offset")
        XCTAssertEqual(farOutside, 0, "the outline is further than 4 pt out")
    }

    func testEachAreaGetsItsOwnOutline() throws {
        let second = CameraBlurArea(rect: CGRect(x: 0.1, y: 0.75, width: 0.3, height: 0.15), origin: .drawn)
        let bitmap = try overlay(model([area, second]))

        // The second area is 90 × 60 pt centred at (75, 330); its outline half axes are 49 and 34.
        let lit = (0 ..< 720).filter { step in
            let angle = 2 * CGFloat.pi * CGFloat(step) / 720
            return brightness(bitmap, x: 75 + 49 * cos(angle), y: 330 + 34 * sin(angle)) > 0.3
        }.count

        XCTAssertGreaterThan(lit, 100, "the second area has no outline")
    }

    func testNothingIsDrawnWhileBlurFacesIsPutAway() throws {
        let model = try model([area])
        let quadrants = try CameraEditFixture.image(width: 30, height: 40)
        func whitePixels(_ bitmap: NSBitmapImageRep) -> Int {
            var count = 0
            for y in stride(from: 0, to: bitmap.pixelsHigh, by: 1) {
                for x in stride(from: 0, to: bitmap.pixelsWide, by: 1) {
                    guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                    if color.redComponent > 0.6, color.greenComponent > 0.6, color.blueComponent > 0.6 {
                        count += 1
                    }
                }
            }
            return count
        }

        let putAway = try bitmap(of: CameraEditedPhoto(model: model, image: quadrants))
        model.toggleTool(.blurFaces)
        let active = try bitmap(of: CameraEditedPhoto(model: model, image: quadrants))

        XCTAssertEqual(whitePixels(putAway), 0, "an outline is drawn with Blur faces put away")
        XCTAssertGreaterThan(whitePixels(active), 50, "no outline is drawn with Blur faces active")
    }
}
