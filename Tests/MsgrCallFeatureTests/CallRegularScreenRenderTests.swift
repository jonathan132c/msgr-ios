import AppKit
import Foundation
@testable import MsgrCallFeature
import MsgrCore
import MsgrDesign
import SwiftUI
import XCTest

/// Does nothing; the render tests only draw.
private struct InertControls: CallSessionControlling {
    func setMuted(_: Bool) async {}
    func end() async {}
    func accept() async {}
    func setCameraEnabled(_: Bool) async {}
    func flipCamera() async {}
}

/// Stands in for the WebRTC renderers: a flat fill per feed, recording which feeds the screen asked for.
private final class FakeRenderers: @unchecked Sendable {
    private let lock = NSLock()
    private var asked: Set<CallVideoFeed> = []

    var feeds: Set<CallVideoFeed> {
        lock.withLock { asked }
    }

    var surface: CallVideoSurface {
        CallVideoSurface { [self] feed in
            lock.withLock { _ = asked.insert(feed) }
            return AnyView(feed == .remote ? MsgrColor.surface : MsgrColor.accent)
        }
    }
}

#if DEBUG
    /// What `CallScreenProbe` reported while one screen drew, with a wait on the reports' own signal.
    @MainActor
    private final class ElementLog {
        private(set) var frames: [String: CGRect] = [:]
        private(set) var labels: [String: String] = [:]
        private var onChange: (() -> Void)?

        init() {
            CallScreenProbe.onElement = { [weak self] id, label, _, frame in
                self?.frames[id] = frame
                self?.labels[id] = label
                self?.onChange?()
            }
            CallScreenProbe.onElementGone = { [weak self] id in
                self?.frames[id] = nil
                self?.labels[id] = nil
            }
        }

        /// Resolves once every id has been reported (bounded by the caller's `fulfillment` timeout).
        func reported(_ ids: [String], in test: XCTestCase) async {
            let done = test.expectation(description: "the probe reported \(ids)")
            let check = { [self] in
                if ids.allSatisfy({ frames[$0] != nil }) {
                    onChange = nil
                    done.fulfill()
                }
            }
            onChange = check
            check()
            await test.fulfillment(of: [done], timeout: 10)
        }
    }

    /// MSGR-32.9-IOS: the regular-width call screen hosted in an AppKit window at the artboard's 1180 x 820 (the
    /// simulator's CallScreenRegularTests drive the real size-class switch), one model state at a time over a fake
    /// session: the same state draws the same pixels, the toggled control repaints in the accent fade, my camera off
    /// asks no local renderer and draws my initials, and a ringing call draws Accept / Decline.
    @MainActor
    final class CallRegularScreenRenderTests: XCTestCase {
        private static let screen = CGSize(width: 1180, height: 820)
        private var window: NSWindow?

        override func tearDown() async throws {
            CallScreenProbe.onElement = nil
            CallScreenProbe.onElementGone = nil
            window?.close()
            window = nil
        }

        private func model(
            direction: CallDirection = .outgoing,
            isVideo: Bool = false,
            videoSurface: CallVideoSurface? = nil,
            selfInitials: String = CallPresenter.selfInitials
        ) -> CallModel {
            let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)
            return CallModel(
                callId: "call-1",
                peerName: "Mara Okafor",
                tintIndex: 3,
                selfInitials: selfInitials,
                direction: direction,
                isVideo: isVideo,
                videoSurface: videoSurface,
                controls: InertControls(),
                now: { fixedNow }
            )
        }

        private func host(_ model: CallModel) -> NSHostingView<some View> {
            let appearance = NSAppearance(named: .darkAqua)
            let host = NSHostingView(
                rootView: CallRegularScreen(model: model) {}
                    .background(CallStyle.Regular.screenBackground)
                    .environment(\.colorScheme, .dark)
                    .environment(\.msgrBlockScreenshots, false)
            )
            host.appearance = appearance
            let window = NSWindow(
                contentRect: CGRect(origin: .zero, size: Self.screen),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.appearance = appearance
            window.contentView = host
            self.window?.close()
            self.window = window
            host.layoutSubtreeIfNeeded()
            host.display()
            return host
        }

        private func pixels(_ host: NSHostingView<some View>) throws -> NSBitmapImageRep {
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds), "the screen did not draw")
            host.cacheDisplay(in: host.bounds, to: bitmap)
            return bitmap
        }

        private func luminance(of bitmap: NSBitmapImageRep, at point: CGPoint) throws -> Double {
            let scale = CGFloat(bitmap.pixelsWide) / Self.screen.width
            let color = try XCTUnwrap(
                bitmap.colorAt(x: Int(point.x * scale), y: Int(point.y * scale))?.usingColorSpace(.sRGB)
            )
            return Double(color.redComponent + color.greenComponent + color.blueComponent) / 3
        }

        private func draw(_ model: CallModel) throws -> Data {
            try XCTUnwrap(pixels(host(model)).tiffRepresentation)
        }

        func testTheSameStateDrawsTheSamePixels() throws {
            XCTAssertEqual(try draw(model(isVideo: true)), try draw(model(isVideo: true)))
        }

        func testMutingAndTheCameraStateRedraw() throws {
            let plain = model(isVideo: true)
            let muted = model(isVideo: true)
            muted.apply(.muted(true))
            let cameraOn = model(isVideo: true)
            cameraOn.apply(.camera(.on))
            let base = try draw(plain)
            XCTAssertNotEqual(base, try draw(muted), "muting did not redraw")
            XCTAssertNotEqual(base, try draw(cameraOn), "turning the camera on did not redraw")
        }

        /// A toggled control is the accent fade; at rest it is the neutral one: the mute control's corner is far
        /// lighter muted than not (the same control, only its state changed).
        func testMutingRepaintsTheMuteControlInTheAccentFade() async throws {
            let log = ElementLog()
            let restHost = host(model(isVideo: true))
            await log.reported(["call-mute"], in: self)
            let control = try XCTUnwrap(log.frames["call-mute"])
            let corner = CGPoint(x: control.minX + 10, y: control.minY + 10)
            let restLuminance = try luminance(of: pixels(restHost), at: corner)

            let muted = model(isVideo: true)
            muted.apply(.muted(true))
            let mutedHost = host(muted)
            let mutedLuminance = try luminance(of: pixels(mutedHost), at: corner)
            XCTAssertGreaterThan(mutedLuminance - restLuminance, 0.3, "the toggled mute control is not the accent fade")
        }

        func testTheTwoTilesAreEqualAndSideBySideAndTheBarIsCentredBelow() async throws {
            let log = ElementLog()
            _ = host(model(isVideo: true))
            await log.reported(["call-peer-tile", "call-self-tile", "call-controls"], in: self)
            let peer = try XCTUnwrap(log.frames["call-peer-tile"])
            let mine = try XCTUnwrap(log.frames["call-self-tile"])
            let bar = try XCTUnwrap(log.frames["call-controls"])

            XCTAssertEqual(peer.width, mine.width, accuracy: 0.5)
            XCTAssertEqual(peer.height, mine.height, accuracy: 0.5)
            XCTAssertEqual(peer.minY, mine.minY, accuracy: 0.5)
            XCTAssertEqual(peer.maxX + CallStyle.Regular.tileGap, mine.minX, accuracy: 0.5)
            XCTAssertEqual(bar.midX, Self.screen.width / 2, accuracy: 0.5)
            XCTAssertGreaterThanOrEqual(bar.minY, peer.maxY)
        }

        func testCameraOffDrawsMyInitialsAndAsksNoLocalRenderer() async {
            let off = FakeRenderers()
            let log = ElementLog()
            let video = model(isVideo: true, videoSurface: off.surface, selfInitials: "JB")
            _ = host(video)
            await log.reported(["call-self-initials"], in: self)
            XCTAssertEqual(log.labels["call-self-initials"], "JB")
            XCTAssertNil(log.frames["call-self-video"], "a live self video drew with the camera off")
            XCTAssertEqual(off.feeds, [.remote], "a local renderer was asked for while the camera is off")

            let on = FakeRenderers()
            let live = model(isVideo: true, videoSurface: on.surface)
            live.apply(.camera(.on))
            _ = host(live)
            await log.reported(["call-self-video"], in: self)
            XCTAssertEqual(on.feeds, [.remote, .local])
        }

        /// MSGR-11.249-IOS: the initials reach the drawn tile, not only the probe's label: with the camera off the
        /// same call with "JB" and with "Y" draws different pixels (and the same initials draw the same ones).
        func testMyInitialsAreDrawnInTheSelfTileWithTheCameraOff() throws {
            let named = try draw(model(isVideo: true, selfInitials: "JB"))
            XCTAssertEqual(named, try draw(model(isVideo: true, selfInitials: "JB")))
            XCTAssertNotEqual(named, try draw(model(isVideo: true, selfInitials: "Y")), "the initials were not drawn")
        }

        func testARingingCallDrawsAcceptAndDeclineInTheBar() async {
            let log = ElementLog()
            _ = host(model(direction: .incoming, isVideo: true))
            await log.reported(["call-accept", "call-leave", "call-controls"], in: self)
            XCTAssertEqual(log.labels["call-accept"], CallPresenter.acceptLabel)
            XCTAssertEqual(log.labels["call-leave"], CallPresenter.declineLabel)
            XCTAssertNil(log.frames["call-camera"], "the camera slot did not give way to Accept")
            XCTAssertNil(log.frames["call-more"], "More did not give way to Accept")
        }
    }
#endif
