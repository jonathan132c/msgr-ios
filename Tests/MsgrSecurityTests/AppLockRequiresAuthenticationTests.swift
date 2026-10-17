import Foundation
import MsgrSecurity
import XCTest

/// Always lets the owner in.
private struct AcceptingAuthenticator: DeviceOwnerAuthenticating {
    func canAuthenticate() -> Bool {
        true
    }

    func authenticate(reason _: String) async -> Bool {
        true
    }
}

/// A monotonic instant the test moves by hand.
@MainActor
private final class HandClock {
    var now: ContinuousClock.Instant = ContinuousClock.now

    func advance(_ seconds: TimeInterval) {
        now = now.advanced(by: .seconds(seconds))
    }
}

/// MSGR-4.10-IOS: `requiresAuthentication` is what a notification asks before it shows message text — true whenever
/// opening the app now would ask the owner to authenticate, including a long background stay that has not yet turned
/// `isLocked` on (that happens only at the next foreground).
@MainActor
final class AppLockRequiresAuthenticationTests: XCTestCase {
    func testADisabledLockNeverRequiresAuthentication() {
        let clock = HandClock()
        let controller = AppLockController(enabled: false, authenticator: AcceptingAuthenticator(), now: { clock.now })
        controller.didEnterBackground()
        clock.advance(3600)
        XCTAssertFalse(controller.requiresAuthentication)
    }

    func testAColdLaunchWithTheLockOnRequiresAuthenticationUntilUnlocked() async {
        let controller = AppLockController(enabled: true, authenticator: AcceptingAuthenticator())
        XCTAssertTrue(controller.requiresAuthentication, "a cold launch starts locked")
        await controller.unlock()
        XCTAssertFalse(controller.requiresAuthentication)
    }

    func testMoreThanTheGraceInTheBackgroundRequiresItBeforeTheNextForeground() async {
        let clock = HandClock()
        let controller = AppLockController(enabled: true, authenticator: AcceptingAuthenticator(), now: { clock.now })
        await controller.unlock()
        controller.didEnterBackground()

        clock.advance(AppLockController.grace)
        XCTAssertFalse(controller.requiresAuthentication, "exactly the grace does not lock")
        XCTAssertFalse(controller.isLocked)

        clock.advance(1)
        XCTAssertTrue(controller.requiresAuthentication, "31 s away must hide previews before the app returns")
        XCTAssertFalse(controller.isLocked, "isLocked itself only turns on at the next foreground")
    }
}
