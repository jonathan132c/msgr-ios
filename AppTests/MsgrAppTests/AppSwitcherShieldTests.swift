import MsgrAppShell
import UIKit
import XCTest

/// AC5 (MSGR-4.8-IOS), app-hosted: the UIKit half of the app-switcher shield. `AppSwitcherShieldControllerTests`
/// (swift test) pins the sequencing; these pin that the host app's delegate actually installed the shield, and that the
/// scene notifications put a real overlay view into a window and take it out again.
@MainActor
final class AppSwitcherShieldTests: XCTestCase {
    /// The test host is Msgr.app, launched through `MsgrAppDelegate` — so this fails if launch never installs it.
    func testTheAppDelegateInstallsTheShieldAtLaunch() {
        XCTAssertTrue(AppSwitcherShield.isInstalled, "MsgrAppDelegate's launch did not install the app-switcher shield")
    }

    func testResignActiveAddsTheOverlayToTheWindowAndBecomeActiveRemovesIt() throws {
        let center = NotificationCenter()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        window.rootViewController = UIViewController()
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let shield = AppSwitcherShield(center: center, window: { _ in window })
        XCTAssertNil(Self.overlay(in: window), "the shield is over the window before the scene ever resigned")

        // A queue: .main observer runs synchronously when posted on the main thread: the effect is there on return.
        center.post(name: UIScene.willDeactivateNotification, object: nil)
        let overlay = try XCTUnwrap(Self.overlay(in: window), "will-deactivate added no shield view to the window")
        XCTAssertTrue(shield.isShowing)
        XCTAssertEqual(overlay.frame, window.bounds, "the shield does not cover the whole window")
        XCTAssertFalse(overlay.isHidden)
        XCTAssertTrue(window.subviews.last === overlay, "the shield is not the topmost view")

        center.post(name: UIScene.didActivateNotification, object: nil)
        XCTAssertNil(Self.overlay(in: window), "did-activate left the shield view in the window")
        XCTAssertNil(overlay.superview)
        XCTAssertFalse(shield.isShowing)

        center.post(name: UIScene.willDeactivateNotification, object: nil)
        center.post(name: UIScene.willDeactivateNotification, object: nil)
        XCTAssertEqual(Self.overlays(in: window).count, 1, "repeated will-deactivate stacked shields")
        center.post(name: UIScene.didActivateNotification, object: nil)
        XCTAssertTrue(Self.overlays(in: window).isEmpty)
    }

    private static func overlays(in window: UIWindow) -> [UIView] {
        window.subviews.filter { $0.accessibilityIdentifier == AppSwitcherShield.accessibilityIdentifier }
    }

    private static func overlay(in window: UIWindow) -> UIView? {
        overlays(in: window).first
    }
}
