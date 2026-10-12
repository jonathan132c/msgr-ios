import MsgrSecurity
import XCTest

/// Records what the controller asked of the window.
@MainActor
private final class FakeShieldHost: ShieldHosting {
    private(set) var events: [String] = []
    private(set) var isShowing = false

    func showShield() {
        events.append("show")
        isShowing = true
    }

    func hideShield() {
        events.append("hide")
        isShowing = false
    }
}

/// AC5 (MSGR-4.8-IOS): the shield overlay is added when the scene resigns active and removed when it becomes active
/// again, every time, with nothing else to switch it on (it is independent of App lock).
@MainActor
final class AppSwitcherShieldControllerTests: XCTestCase {
    func testTheShieldIsAddedOnResignActiveAndRemovedOnBecomeActive() {
        let host = FakeShieldHost()
        let controller = AppSwitcherShieldController(host: host)
        XCTAssertFalse(host.isShowing, "the shield is up before the scene ever resigned")

        controller.sceneWillResignActive()
        XCTAssertTrue(host.isShowing)
        XCTAssertTrue(controller.isShielded)

        controller.sceneDidBecomeActive()
        XCTAssertFalse(host.isShowing)
        XCTAssertFalse(controller.isShielded)

        controller.sceneWillResignActive()
        controller.sceneDidBecomeActive()
        XCTAssertEqual(host.events, ["show", "hide", "show", "hide"])
    }

    func testRepeatedNotificationsNeverStackOrUnderflowTheShield() {
        let host = FakeShieldHost()
        let controller = AppSwitcherShieldController(host: host)

        controller.sceneDidBecomeActive()
        controller.sceneWillResignActive()
        controller.sceneWillResignActive()
        controller.sceneDidBecomeActive()
        controller.sceneDidBecomeActive()

        XCTAssertEqual(host.events, ["show", "hide"])
    }
}
