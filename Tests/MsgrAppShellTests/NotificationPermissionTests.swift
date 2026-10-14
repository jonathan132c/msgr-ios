import Foundation
@testable import MsgrAppShell
import MsgrSettingsFeature
import MsgrStorage
import XCTest

/// MSGR-2.9-IOS AC7 / step 1 diagnosis: the launch path asks the system only while the permission is undetermined. An
/// upgraded build-8 account whose choice is already made — denied or authorized — goes through the full foreground
/// path with ZERO requests and its status unchanged; a fresh install is asked exactly once.
@MainActor
final class NotificationPermissionTests: XCTestCase {
    private func model(
        _ authorizer: ScriptedAuthorizer,
        pushRegistrations: @escaping @MainActor () -> Void
    ) -> DeliveryModel {
        DeliveryModel(
            client: RouteStubURLProtocol.makeServer().client,
            makeParts: { _ in throw MsgrStorageError.couldNotOpenDatabase },
            notifier: RecordingNotifier(),
            authorizer: authorizer,
            registerForPush: pushRegistrations
        )
    }

    func testAnUpgradedAccountsDecidedChoiceIsNeverReRequested() async {
        for choice in [NotificationAuthorization.denied, .authorized, .provisional] {
            let authorizer = ScriptedAuthorizer(choice)
            var registrations = 0
            let delivery = model(authorizer) { registrations += 1 }

            delivery.foreground()
            await delivery.permissionCheck?.value
            delivery.background()
            delivery.foreground()

            XCTAssertEqual(authorizer.requestCount, 0, "\(choice) was re-requested")
            XCTAssertEqual(authorizer.status, choice, "the OS choice changed")
            XCTAssertEqual(registrations, 1, "APNs registration runs once per process")
        }
    }

    func testAFreshInstallIsAskedExactlyOnce() async {
        let authorizer = ScriptedAuthorizer(.notDetermined)
        let delivery = model(authorizer) {}

        delivery.foreground()
        await delivery.permissionCheck?.value
        delivery.background()
        delivery.foreground()

        XCTAssertEqual(authorizer.requestCount, 1)
        XCTAssertEqual(authorizer.status, .authorized)
    }
}
