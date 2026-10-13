import Foundation
import MsgrSecurity
import XCTest

/// A scripted `DeviceOwnerAuthenticating`: answers `authenticate` from `results` in order (false once exhausted) and
/// counts every call. Lock-guarded, as the protocol is `Sendable`.
private final class FakeAuthenticator: DeviceOwnerAuthenticating, @unchecked Sendable {
    private let lock = NSLock()
    private var results: [Bool]
    private var calls = 0
    private let available: Bool

    init(results: [Bool] = [], available: Bool = true) {
        self.results = results
        self.available = available
    }

    var authenticateCalls: Int {
        lock.withLock { calls }
    }

    func canAuthenticate() -> Bool {
        available
    }

    func authenticate(reason _: String) async -> Bool {
        lock.withLock {
            calls += 1
            return results.isEmpty ? false : results.removeFirst()
        }
    }
}

/// A monotonic clock the test moves by hand (the controller's clock is `ContinuousClock`, never the wall clock).
@MainActor
private final class ManualClock {
    var now: ContinuousClock.Instant = ContinuousClock.now

    func advance(_ seconds: TimeInterval) {
        now = now.advanced(by: .seconds(seconds))
    }
}

/// AC3 (MSGR-4.8-IOS): with App lock on, a return to the foreground after 31 s in the background locks until the owner
/// authenticates; after 29 s nothing is shown. A failed or cancelled evaluation keeps the lock; a cold launch locks;
/// turning the lock off needs a successful evaluation.
@MainActor
final class AppLockControllerTests: XCTestCase {
    func testBackgroundedFor31SecondsLocksUntilEvaluationSucceeds() async {
        let clock = ManualClock()
        let authenticator = FakeAuthenticator(results: [true, false, true])
        let controller = AppLockController(enabled: true, authenticator: authenticator, now: { clock.now })
        let launched = await controller.unlock()
        XCTAssertTrue(launched)
        XCTAssertFalse(controller.isLocked)

        controller.didEnterBackground()
        clock.advance(31)
        controller.willEnterForeground()

        XCTAssertTrue(controller.isLocked, "31 s in the background did not lock")
        let failed = await controller.unlock()
        XCTAssertFalse(failed)
        XCTAssertTrue(controller.isLocked, "a failed evaluation dismissed the lock")
        XCTAssertEqual(authenticator.authenticateCalls, 2)
        let succeeded = await controller.unlock()
        XCTAssertTrue(succeeded)
        XCTAssertFalse(controller.isLocked)
        XCTAssertEqual(authenticator.authenticateCalls, 3, "one evaluation per attempt")
    }

    func testBackgroundedFor29SecondsShowsNoLock() async {
        let clock = ManualClock()
        let authenticator = FakeAuthenticator(results: [true])
        let controller = AppLockController(enabled: true, authenticator: authenticator, now: { clock.now })
        await controller.unlock()
        XCTAssertEqual(authenticator.authenticateCalls, 1)

        controller.didEnterBackground()
        clock.advance(29)
        controller.willEnterForeground()

        XCTAssertFalse(controller.isLocked, "29 s in the background locked")
        XCTAssertEqual(authenticator.authenticateCalls, 1, "an evaluation ran without a lock")
    }

    func testExactlyTheGraceDoesNotLock() async {
        let clock = ManualClock()
        let controller = AppLockController(
            enabled: true,
            authenticator: FakeAuthenticator(results: [true]),
            now: { clock.now }
        )
        await controller.unlock()

        controller.didEnterBackground()
        clock.advance(AppLockController.grace)
        controller.willEnterForeground()

        XCTAssertEqual(AppLockController.grace, 30)
        XCTAssertFalse(controller.isLocked, "the lock needs MORE than 30 s")
    }

    /// MSGR-11.17-IOS: the default clock is `ContinuousClock`, so the stay is measured monotonically — the type
    /// rules out a wall-clock reading that moving the clock back could shrink. (A wall-clock rollback cannot itself be
    /// driven from XCTest; this pins that the default-clock path still measures a short stay as short.)
    func testBackgroundTimeIsMeasuredOnTheMonotonicClock() async {
        let controller = AppLockController(enabled: true, authenticator: FakeAuthenticator(results: [true]))
        await controller.unlock()

        controller.didEnterBackground()
        controller.willEnterForeground()

        XCTAssertFalse(controller.isLocked, "an immediate return on the default clock locked")
    }

    func testAColdLaunchWithTheLockOnStartsLocked() {
        let controller = AppLockController(enabled: true, authenticator: FakeAuthenticator())
        XCTAssertTrue(controller.isLocked)
        let off = AppLockController(enabled: false, authenticator: FakeAuthenticator())
        XCTAssertFalse(off.isLocked)
    }

    func testACancelledEvaluationKeepsTheLock() async {
        let authenticator = FakeAuthenticator(results: [false])
        let controller = AppLockController(enabled: true, authenticator: authenticator)

        let unlocked = await controller.unlock()

        XCTAssertFalse(unlocked)
        XCTAssertTrue(controller.isLocked)
        XCTAssertFalse(controller.isAuthenticating)
    }

    func testWithTheLockOffTheForegroundNeverLocks() {
        let clock = ManualClock()
        let authenticator = FakeAuthenticator()
        let controller = AppLockController(enabled: false, authenticator: authenticator, now: { clock.now })

        controller.didEnterBackground()
        clock.advance(3600)
        controller.willEnterForeground()

        XCTAssertFalse(controller.isLocked)
        XCTAssertEqual(authenticator.authenticateCalls, 0)
    }

    func testAForegroundWithoutABackgroundNeverLocks() async {
        let clock = ManualClock()
        let controller = AppLockController(
            enabled: true,
            authenticator: FakeAuthenticator(results: [true]),
            now: { clock.now }
        )
        await controller.unlock()
        clock.advance(3600)

        controller.willEnterForeground()

        XCTAssertFalse(controller.isLocked, "an inactive -> active hop (no background) locked")
    }

    func testTurningTheLockOffRequiresASuccessfulEvaluation() async {
        let authenticator = FakeAuthenticator(results: [true, false, true])
        let controller = AppLockController(enabled: true, authenticator: authenticator)
        await controller.unlock()

        let refused = await controller.setEnabled(false)
        XCTAssertTrue(refused, "a failed evaluation turned the lock off")
        XCTAssertTrue(controller.isEnabled)

        let turnedOff = await controller.setEnabled(false)
        XCTAssertFalse(turnedOff)
        XCTAssertFalse(controller.isEnabled)
        XCTAssertEqual(authenticator.authenticateCalls, 3)
    }

    func testTurningTheLockOnNeedsADeviceThatCanAuthenticate() async {
        let unable = AppLockController(enabled: false, authenticator: FakeAuthenticator(available: false))
        let refused = await unable.setEnabled(true)
        XCTAssertFalse(refused)
        XCTAssertFalse(unable.isEnabled)

        let able = FakeAuthenticator()
        let controller = AppLockController(enabled: false, authenticator: able)
        let enabled = await controller.setEnabled(true)
        XCTAssertTrue(enabled)
        XCTAssertTrue(controller.isEnabled)
        XCTAssertFalse(controller.isLocked, "turning the lock on locked the app under the user")
        XCTAssertEqual(able.authenticateCalls, 0)
    }
}
