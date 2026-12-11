@testable import MsgrCallFeature
import UIKit
import XCTest

/// MSGR-32.9-IOS AC2: one hosted call driven regular → compact → regular over a counting fake session. The screen
/// must read the SAME `CallModel` in every layout and make no call on the session (accept and end are the only
/// reconnect or renegotiation entries it could reach, setCameraEnabled and flipCamera the only camera ones), and the
/// layout itself must change as measured: side by side tiles at regular, the self-view inside the peer tile and the
/// compact Minimize call at compact. Every wait is on the probe's own signal, bounded.
@MainActor
final class CallScreenFlipTests: XCTestCase {
    private var window: UIWindow?

    override func tearDown() async throws {
        CallScreenProbe.onLayout = nil
        CallScreenProbe.onElement = nil
        CallScreenProbe.onElementGone = nil
        window?.isHidden = true
        window = nil
    }

    func testFlippingRegularCompactRegularKeepsTheSameCallModelAndTouchesNoSessionControl() async throws {
        try await assertFlipKeepsTheSameCall(throughContainer: true)
    }

    /// The same flip, applied as a window-level trait override.
    func testAWindowLevelOverrideFlipKeepsTheSameCallModelToo() async throws {
        try await assertFlipKeepsTheSameCall(throughContainer: false)
    }

    private func assertFlipKeepsTheSameCall(throughContainer: Bool) async throws {
        let log = CallScreenProbeLog()
        let session = CountingCallSession()
        let model = CallScreenHosting.makeModel(session: session, renderers: CallScreenFakeRenderers())
        model.apply(.phase(.connected))
        model.apply(.muted(true))
        model.apply(.camera(.on))
        let connectedAt = try XCTUnwrap(model.connectedAt)
        let window = CallScreenHosting.host(model, sizeClass: .regular, throughContainer: throughContainer)
        self.window = window
        let tiles = ["call-peer-tile", "call-self-tile"]

        await waitUntil("the first regular layout", log) {
            log.layouts.count == 1 && log.has(tiles + ["call-back-to-chat"])
        }
        let first = try (log.element("call-peer-tile").frame, log.element("call-self-tile").frame)
        XCTAssertEqual(first.0.minY, first.1.minY, accuracy: 0.5, "regular: the tiles are not side by side")
        XCTAssertLessThan(first.0.maxX, first.1.minX)

        log.resetElements()
        CallScreenHosting.flip(window, to: .compact)
        await waitUntil("the compact layout", log) { log.layouts.count == 2 && log.has(tiles + ["call-minimize"]) }
        let peer = try log.element("call-peer-tile").frame
        let mine = try log.element("call-self-tile").frame
        XCTAssertTrue(
            peer.insetBy(dx: -0.5, dy: -0.5).contains(mine),
            "compact: the self-view is not inside the peer tile"
        )
        XCTAssertNil(log.elements["call-back-to-chat"], "Back to chat drew at compact width")
        XCTAssertTrue(log.gone.contains("call-back-to-chat"), "the regular header outlived the flip: \(log.gone)")

        log.resetElements()
        CallScreenHosting.flip(window, to: .regular)
        await waitUntil("the second regular layout", log) {
            log.layouts.count == 3 && log.has(tiles + ["call-back-to-chat"])
        }

        let windowClass = window.traitCollection.horizontalSizeClass.rawValue
        let hostClass = window.rootViewController?.traitCollection.horizontalSizeClass.rawValue ?? -1
        XCTAssertEqual(
            log.layouts.map(\.layout), [.regular, .compact, .regular],
            "elements \(log.elements.keys.sorted()), gone \(log.gone), window \(windowClass), host \(hostClass)"
        )
        XCTAssertEqual(Set(log.layouts.map(\.model)), [ObjectIdentifier(model)], "a layout read another call model")
        XCTAssertEqual(session.recorded, [], "the flip reached the call session: \(session.recorded)")
        XCTAssertEqual(model.connectedAt, connectedAt)
        XCTAssertTrue(model.isMuted)
        XCTAssertEqual(model.camera, .on)
        XCTAssertEqual(model.phase, .connected)
    }
}
