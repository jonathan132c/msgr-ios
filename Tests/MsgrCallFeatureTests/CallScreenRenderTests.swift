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
}

/// MSGR-8.3-IOS: the call screen hosted in an AppKit window on macOS, one model state at a time (the simulator UI
/// tests drive it end to end): the same state draws the same pixels, and a state change redraws.
@MainActor
final class CallScreenRenderTests: XCTestCase {
    private static let screen = CGSize(width: 390, height: 844)
    private func model(direction: CallDirection = .outgoing) -> CallModel {
        let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)
        return CallModel(
            callId: "call-1",
            peerName: "Mara Okafor",
            tintIndex: 3,
            direction: direction,
            controls: InertControls(),
            now: { fixedNow }
        )
    }

    private func draw(_ model: CallModel) throws -> Data {
        let host = NSHostingView(
            rootView: CallScreenView(model: model)
                .environment(\.msgrBlockScreenshots, false)
        )
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: Self.screen),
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
        XCTAssertEqual(bitmap.size, Self.screen)
        return try XCTUnwrap(bitmap.tiffRepresentation)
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
}
