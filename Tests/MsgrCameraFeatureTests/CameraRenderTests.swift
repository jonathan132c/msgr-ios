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
}
