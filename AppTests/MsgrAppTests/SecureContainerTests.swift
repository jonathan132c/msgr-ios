import MsgrDesign
import SwiftUI
import UIKit
import XCTest

/// MSGR-4.8-IOS's protected screens, app-hosted on the simulator's real UIKit (MSGR-4.13-IOS AC4 runs
/// it beside the relayout regressions). `SecureContainer`'s controller hosts a scrolling message list,
/// the shape `.msgrSensitiveScreen(.conversation)` protects, inside the secure text field's
/// capture-excluded canvas while Block screenshots is on. It takes the SAME view out when blocking is
/// turned off and puts it back when it is on again, so the list keeps its state. `swift test` cannot
/// see any of this: on macOS the container passes its content through.
@MainActor
final class SecureContainerTests: XCTestCase {
    func testAnEnabledContainerHostsTheListInsideTheCaptureExcludedCanvas() {
        let controller = SecureHostingController(rootView: ScrollingRows(), enabled: true)
        let window = Self.window(showing: controller)
        defer { window.isHidden = true }

        XCTAssertTrue(controller.isSecured, "the list is not inside the secure canvas: screenshots would capture it")
        XCTAssertFalse(controller.contentView.superview === controller.view, "the list sits in the root view")
        XCTAssertTrue(controller.contentView.window === window, "the secured list is not on screen")
        XCTAssertFalse(controller.isShieldVisible, "the recording shield covers the list with no capture running")
    }

    func testTurningBlockingOffAndOnMovesTheSameListOutOfTheCanvasAndBack() {
        let controller = SecureHostingController(rootView: ScrollingRows(), enabled: true)
        let window = Self.window(showing: controller)
        defer { window.isHidden = true }
        let list = controller.contentView
        XCTAssertTrue(controller.isSecured)

        controller.enabled = false
        XCTAssertFalse(controller.isSecured)
        XCTAssertTrue(controller.contentView === list, "turning blocking off replaced the hosted list")
        XCTAssertTrue(list.superview === controller.view, "an unprotected list is not hosted plainly in the root")

        controller.enabled = true
        XCTAssertTrue(controller.isSecured, "turning blocking back on left the list outside the secure canvas")
        XCTAssertTrue(controller.contentView === list, "turning blocking on replaced the hosted list")
        XCTAssertTrue(list.window === window)
    }

    private static func window(showing controller: UIViewController) -> UIWindow {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.loadViewIfNeeded()
        window.layoutIfNeeded()
        return window
    }
}

/// A lazy, scrolling list of mixed-height rows: the shape of the conversation's message list.
private struct ScrollingRows: View {
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(0 ..< 40, id: \.self) { index in
                    Text(String(repeating: "Protected row \(index) ", count: index % 4 + 1))
                }
            }
        }
    }
}
