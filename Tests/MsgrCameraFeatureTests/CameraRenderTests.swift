import AppKit
import Foundation
@testable import MsgrCameraFeature
import MsgrCore
import MsgrDesign
import SwiftUI
import XCTest

/// The first sensitive screen a hosted view published, signalled to the test as it arrives.
private final class PublishedScreen: @unchecked Sendable {
    private let lock = NSLock()
    private var value: SensitiveScreen?
    let arrived = XCTestExpectation(description: "the screen published its sensitive-screen registration")

    var screen: SensitiveScreen? {
        lock.withLock { value }
    }

    func record(_ screen: SensitiveScreen?) {
        guard let screen else { return }
        let first = lock.withLock {
            defer { value = screen }
            return value == nil
        }
        if first {
            arrived.fulfill()
        }
    }
}

/// MSGR-31.2-IOS (AC8): the camera and its review are each registered as a sensitive screen with the screen-capture
/// protection (`msgrSensitiveScreen`, which hosts them in the secure container) — observed where SwiftUI publishes the
/// registration, one test per screen. Also: the same state draws the same pixels; the grid and denied states redraw.
@MainActor
final class CameraRenderTests: XCTestCase {
    private static let screen = CGSize(width: 390, height: 844)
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
        permission: CameraPermission = .authorized,
        settings: CameraSettings = .defaults
    ) throws -> CameraModel {
        try CameraModel(
            capture: RecordingCapture(),
            authorization: StubAuthorization(permission),
            settings: MemorySettings(settings),
            store: CameraCaptureStore(base: XCTUnwrap(base))
        )
    }

    @discardableResult
    private func host(_ view: some View, published: PublishedScreen? = nil) throws -> Data {
        let host = NSHostingView(
            rootView: view
                .environment(\.msgrBlockScreenshots, false)
                .onPreferenceChange(MsgrSensitiveScreenKey.self) { screen in published?.record(screen) }
        )
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: Self.screen),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        windows.append(window)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        host.display()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds), "the screen did not draw")
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return try XCTUnwrap(bitmap.tiffRepresentation)
    }

    private func camera(_ model: CameraModel) -> some View {
        CameraScreenView(model: model, preview: nil, onClose: {}, onOpenSettings: {})
    }

    func testTheCameraScreenRegistersAsTheSensitiveCameraScreen() async throws {
        let published = PublishedScreen()
        let model = try model()
        await model.open()
        try host(camera(model), published: published)
        await fulfillment(of: [published.arrived], timeout: 5)
        XCTAssertEqual(published.screen, .camera)
    }

    func testTheReviewRegistersAsTheSensitiveCameraReviewScreen() async throws {
        let published = PublishedScreen()
        let capture = try CameraCaptureStore(base: XCTUnwrap(base)).write(Data([0xFF, 0xD8]))
        try host(CameraReviewView(capture: capture, onBack: {}, onClose: {}), published: published)
        await fulfillment(of: [published.arrived], timeout: 5)
        XCTAssertEqual(published.screen, .cameraReview)
    }

    /// The camera screen hands a capture under review to the `.cameraReview` placeholder slot.
    func testACaptureUnderReviewShowsTheReviewScreen() async throws {
        let published = PublishedScreen()
        let model = try model()
        await model.open()
        await model.shutterTapped()
        XCTAssertNotNil(model.review)
        try host(camera(model), published: published)
        await fulfillment(of: [published.arrived], timeout: 5)
        XCTAssertEqual(published.screen, .cameraReview)
    }

    func testPickedPhotoShowsSendReviewBeforeItsBytesArrive() async throws {
        let published = PublishedScreen()
        let model = try model()
        await model.open()
        _ = try XCTUnwrap(model.preparePhotoImport())
        defer { model.backFromReview() }
        let seams = CameraSendSeams(recipients: { [] }, send: { _ in CameraSendResult() }, hdDefault: { false })
        try host(
            CameraScreenView(
                model: model, preview: nil, onClose: {}, onOpenSettings: {},
                review: CameraScreenView.sendReview(seams: seams, destination: .chatList)
            ),
            published: published
        )
        await fulfillment(of: [published.arrived], timeout: 5)
        XCTAssertNil(model.photoImportTask, "The picker has not finished dismissing")
        XCTAssertNil(model.review, "The provider has not been read")
        XCTAssertEqual(published.screen, .cameraReview, "Send to must replace the viewfinder during transfer")
    }

    func testTheSameStateDrawsTheSamePixelsAndTheGridAndDeniedStatesRedraw() async throws {
        let plain = try model()
        await plain.open()
        let again = try model()
        await again.open()
        let gridded = try model(settings: CameraSettings(flash: .auto, showsGrid: true))
        await gridded.open()
        let denied = try model(permission: .denied)
        await denied.open()

        let pixels = try host(camera(plain))
        XCTAssertEqual(pixels, try host(camera(again)))
        XCTAssertNotEqual(pixels, try host(camera(gridded)), "the grid overlay did not draw")
        XCTAssertNotEqual(pixels, try host(camera(denied)), "denied drew the viewfinder")
    }

    /// MSGR-11.216-IOS: the zoom chip is laid out as the artboard draws it (`padding: 4px; gap: 4px`, 36 pt pills) —
    /// the chip's measured width, not the pills' presence. The 44 pt hit targets reach past the drawn pills without
    /// taking layout width (each pill's measured ≥ 44 pt frame is CameraUITests' AC9 case).
    func testTheZoomChipKeepsTheArtboardsFourPointPaddingAndGap() async throws {
        let model = try model()
        await model.open()
        XCTAssertEqual(model.pills.count, 3)
        let host = NSHostingView(rootView: CameraZoomPills(model: model))
        let pills = CGFloat(model.pills.count)
        let expected = 2 * CameraStyle.zoomPadding + pills * CameraStyle.zoomPillMinWidth
            + (pills - 1) * CameraStyle.zoomGap
        XCTAssertEqual(host.fittingSize.width, expected, accuracy: 0.01, "the zoom chip is not 4 pt padding + 4 pt gap")
        XCTAssertEqual(expected, 124)
    }

    /// MSGR-11.216-IOS: with access denied the shutter and Flip are drawn disabled and dimmed, not live controls that
    /// silently do nothing — the control area redraws against the granted one.
    func testDeniedDrawsTheShutterAndFlipDimmed() async throws {
        let granted = try model()
        await granted.open()
        let denied = try model(permission: .denied)
        await denied.open()

        let grantedPixels = try host(CameraControlArea(model: granted, vertical: false, onPickPhoto: {}))
        XCTAssertEqual(grantedPixels, try host(CameraControlArea(model: granted, vertical: false, onPickPhoto: {})))
        XCTAssertNotEqual(
            grantedPixels,
            try host(CameraControlArea(model: denied, vertical: false, onPickPhoto: {})),
            "denied drew the shutter and Flip as live controls"
        )
        XCTAssertFalse(CameraStyle.capturesEnabled(permission: .denied))
        XCTAssertFalse(CameraStyle.capturesEnabled(permission: .notDetermined))
        XCTAssertTrue(CameraStyle.capturesEnabled(permission: .authorized))
    }

    /// MSGR-31.4-IOS: Video mode redraws the shutter's fill (the warn fade), and recording redraws it again (the 30 pt
    /// square). Each model is in its state before it is drawn, so no animation is in flight.
    func testVideoModeAndRecordingRedrawTheShutter() async throws {
        let photo = try model()
        await photo.open()
        let video = try model()
        await video.open()
        video.selectMode(.video)
        let recording = try model()
        await recording.open()
        recording.selectMode(.video)
        await recording.shutterTapped()
        XCTAssertTrue(recording.isRecording)

        let area = { (model: CameraModel) in CameraControlArea(model: model, vertical: false, onPickPhoto: {}) }
        let photoPixels = try host(area(photo))
        let videoPixels = try host(area(video))
        XCTAssertNotEqual(photoPixels, videoPixels, "Video mode drew Photo's white shutter")
        XCTAssertNotEqual(videoPixels, try host(area(recording)), "recording did not redraw the shutter's shape")
        await recording.close()
    }
}
