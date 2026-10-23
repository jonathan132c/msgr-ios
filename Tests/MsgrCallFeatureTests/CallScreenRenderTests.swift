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

/// The last sensitive screen the hosted view published (MSGR-8.4-IOS), signalled to the test as it arrives.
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

/// MSGR-11.46-IOS: every distinct copy of a view SwiftUI builds, told apart by a per-identity token, so a
/// re-evaluation of the same copy is not counted twice. The first copy and any second copy are signalled to the test.
private final class BuiltCopies: @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: Set<UUID> = []
    let first = XCTestExpectation(description: "the bar's content was built")
    let second = XCTestExpectation(description: "the bar's content was built a second time")

    init() {
        second.isInverted = true
    }

    func record(_ token: UUID) {
        let count = lock.withLock {
            tokens.insert(token).inserted ? tokens.count : 0
        }
        if count == 1 {
            first.fulfill()
        } else if count == 2 {
            second.fulfill()
        }
    }
}

/// One token per view identity: `@StateObject` evaluates its initializer once per identity, unlike a `@State` initial
/// value, which is computed with the (shared) view value.
private final class ProbeIdentity: ObservableObject {
    let token = UUID()
}

/// A bar-sized fill that records its identity each time SwiftUI evaluates it.
private struct BuildProbe: View {
    let copies: BuiltCopies
    @StateObject private var identity = ProbeIdentity()

    var body: some View {
        copies.record(identity.token)
        return MsgrColor.accent.frame(maxWidth: .infinity, minHeight: 44)
    }
}

/// MSGR-8.3-IOS: the call screen hosted in an AppKit window on macOS, one model state at a time (the simulator UI
/// tests drive it end to end): the same state draws the same pixels, and a state change redraws.
@MainActor
final class CallScreenRenderTests: XCTestCase {
    private static let screen = CGSize(width: 390, height: 844)
    private func model(
        direction: CallDirection = .outgoing,
        isVideo: Bool = false,
        videoSurface: CallVideoSurface? = nil
    ) -> CallModel {
        let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)
        return CallModel(
            callId: "call-1",
            peerName: "Mara Okafor",
            tintIndex: 3,
            direction: direction,
            isVideo: isVideo,
            videoSurface: videoSurface,
            controls: InertControls(),
            now: { fixedNow }
        )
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

    private func draw(_ model: CallModel, published: PublishedScreen? = nil) throws -> Data {
        try draw(CallScreenView(model: model) {}, size: Self.screen, published: published)
    }

    /// MSGR-8.6-IOS: the green active-call banner, drawn alone at the width of the screen.
    private func drawBanner(_ model: CallModel, published: PublishedScreen? = nil) throws -> Data {
        try draw(ActiveCallBanner(model: model) {}, size: Self.banner, published: published)
    }

    private static let banner = CGSize(width: 390, height: 44)

    private func draw(_ view: some View, size: CGSize, published: PublishedScreen?) throws -> Data {
        let host = NSHostingView(
            rootView: view
                .environment(\.msgrBlockScreenshots, false)
                .onPreferenceChange(MsgrSensitiveScreenKey.self) { screen in published?.record(screen) }
        )
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        host.display()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds), "the screen did not draw")
        host.cacheDisplay(in: host.bounds, to: bitmap)
        XCTAssertEqual(bitmap.size, size)
        return try XCTUnwrap(bitmap.tiffRepresentation)
    }

    // MARK: MSGR-8.6-IOS

    /// The banner draws the call it returns to: the same state draws the same pixels, and the state line (the running
    /// duration once connected) redraws it, and a video call draws its own glyph.
    func testTheActiveCallBannerDrawsItsCallsState() throws {
        let ringing = try drawBanner(model())
        XCTAssertEqual(ringing, try drawBanner(model()))
        let connected = model()
        connected.apply(.phase(.connected))
        XCTAssertNotEqual(ringing, try drawBanner(connected), "the banner did not follow its call's state")
        XCTAssertNotEqual(ringing, try drawBanner(model(isVideo: true)), "a video call drew the voice glyph")
    }

    /// The banner shows the peer's name and the call's state outside every sensitive screen, so it carries its own
    /// screenshot protection: it registers as a sensitive bar (hosted in a SecureContainer while Block screenshots is
    /// on), observed where SwiftUI publishes the registration.
    func testTheActiveCallBannerIsHostedAsASensitiveBar() async {
        let protected = XCTestExpectation(description: "the banner published its sensitive-bar registration")
        protected.assertForOverFulfill = false
        let host = NSHostingView(
            rootView: ActiveCallBanner(model: model()) {}
                .onPreferenceChange(MsgrSensitiveBarKey.self) { registered in
                    if registered {
                        protected.fulfill()
                    }
                }
        )
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: Self.banner),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        await fulfillment(of: [protected], timeout: 5)
    }

    // MARK: MSGR-11.46-IOS

    /// A sensitive bar builds its content ONCE: the banner's 1 Hz timeline must not run twice for as long as a call is
    /// minimized (the MSGR-8.6-IOS host laid out a hidden copy and drew a second copy in the container over it).
    func testTheSensitiveBarBuildsItsContentOnce() async {
        let copies = BuiltCopies()
        let host = NSHostingView(rootView: BuildProbe(copies: copies).msgrSensitiveBar())
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: Self.banner),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        host.display()
        await fulfillment(of: [copies.first], timeout: 5)
        // Inverted, bounded: a second copy built within the second fails the test.
        await fulfillment(of: [copies.second], timeout: 1)
    }

    func testTheSameStateDrawsTheSamePixels() throws {
        XCTAssertEqual(try draw(model()), try draw(model()))
    }

    func testMutingAndTheRelayLineRedraw() async throws {
        let plain = model()
        let changed = model()
        await changed.toggleMute()
        changed.apply(.transport(.relayed))

        XCTAssertNotEqual(try draw(plain), try draw(changed))
    }

    func testAnIncomingCallDrawsAccept() throws {
        XCTAssertNotEqual(try draw(model()), try draw(model(direction: .incoming)))
    }

    // MARK: MSGR-8.4-IOS

    func testAVideoCallDrawsItsOwnLayoutAndTheCameraStateRedraws() throws {
        let voice = try draw(model())
        let video = model(isVideo: true)
        let cameraOff = try draw(video)
        XCTAssertNotEqual(voice, cameraOff, "a video call drew the voice layout")
        XCTAssertEqual(cameraOff, try draw(model(isVideo: true)))

        video.apply(.camera(.on))
        XCTAssertNotEqual(cameraOff, try draw(video), "turning the camera on did not redraw the self-view")
    }

    /// The remote tile always hosts the injected renderer; the self-view hosts the camera preview ONLY while the camera
    /// is on — a denied or off camera never draws a live preview.
    func testTheRenderersAreHostedAndTheLocalPreviewOnlyWhileTheCameraIsOn() throws {
        let renderers = FakeRenderers()
        let denied = model(isVideo: true, videoSurface: renderers.surface)
        denied.apply(.camera(.denied))
        let deniedPixels = try draw(denied)
        XCTAssertEqual(renderers.feeds, [.remote], "a denied camera drew a local preview")
        XCTAssertNotEqual(deniedPixels, try draw(model(isVideo: true)), "the remote renderer was not hosted")

        let live = model(isVideo: true, videoSurface: renderers.surface)
        live.apply(.camera(.on))
        XCTAssertNotEqual(deniedPixels, try draw(live))
        XCTAssertEqual(renderers.feeds, [.remote, .local])

        let voice = model(videoSurface: renderers.surface)
        XCTAssertNil(voice.videoSurface, "a voice call kept the video renderers")
    }

    /// AC4's sensitive-screen registration, observed where SwiftUI publishes it: both layouts register `.call`.
    func testVoiceAndVideoCallScreensRegisterAsTheSensitiveCallScreen() async throws {
        for isVideo in [false, true] {
            let published = PublishedScreen()
            _ = try draw(model(isVideo: isVideo), published: published)
            await fulfillment(of: [published.arrived], timeout: 5)
            XCTAssertEqual(published.screen, .call, "video: \(isVideo)")
        }
    }

    func testTheSelfViewRestsInTheCornerAndADragStaysInsideTheRemoteTile() {
        let container = CGSize(width: 366, height: 600)
        let size = CGSize(width: CallStyle.selfViewWidth, height: CallStyle.selfViewHeight)
        let inset = CallStyle.selfViewInset

        let moved = CallSelfViewPlacement.clamped(
            offset: .zero, translation: CGSize(width: -100, height: 200),
            container: container, size: size, inset: inset
        )
        XCTAssertEqual(moved, CGSize(width: -100, height: 200), "a drag inside the tile moved by its translation")

        let flung = CallSelfViewPlacement.clamped(
            offset: moved, translation: CGSize(width: -1000, height: 1000),
            container: container, size: size, inset: inset
        )
        XCTAssertEqual(flung.width, -(container.width - size.width - 2 * inset))
        XCTAssertEqual(flung.height, container.height - size.height - 2 * inset)

        let back = CallSelfViewPlacement.clamped(
            offset: flung, translation: CGSize(width: 5000, height: -5000),
            container: container, size: size, inset: inset
        )
        XCTAssertEqual(back, .zero, "the self-view left the tile past its resting corner")
    }
}
