import MsgrCore
@testable import MsgrSettingsFeature
import XCTest

/// MSGR-32.15-IOS: the Privacy model's registration lock exists only where `SettingsRowBuilder` allows it. A linked
/// device has no row, and a stale view or an accessibility action that still reaches the model's entry points opens no
/// PIN sheet and sends nothing.
@MainActor
final class PrivacySettingsLinkedModeTests: XCTestCase {
    private func makeModel(
        mode: SettingsAccountMode, lock: RecordingRegistrationLock = RecordingRegistrationLock(), locked: Bool = false
    ) -> (PrivacySettingsModel, InMemoryPreferences) {
        var preferences = PrivacyPreferences.defaults
        preferences.registrationLockOn = locked
        let store = InMemoryPreferences(preferences)
        return (PrivacySettingsModel(accountMode: mode, store: store, registrationLock: lock, appLock: nil), store)
    }

    /// With the lock ON, so the row would be present were it not gated.
    func testLinkedModeRefusesRegistrationLockTap() async {
        let lock = RecordingRegistrationLock()
        let (model, store) = makeModel(mode: .linkedDevice, lock: lock, locked: true)
        XCTAssertFalse(model.sections.flatMap(\.rows).contains { $0.kind == .registrationLock })

        model.registrationLockTapped()
        model.beginPinEntry()
        model.pinEntry = "123456"
        model.pinConfirmation = "123456"
        let set = await model.submitPin()
        let cleared = await model.clearRegistrationLock()

        XCTAssertFalse(model.isEditingPin, "the PIN sheet opened on a linked device")
        XCTAssertFalse(model.isChoosingRegistrationLockAction)
        XCTAssertFalse(set)
        XCTAssertFalse(cleared)
        XCTAssertEqual(lock.setCalls, 0)
        XCTAssertEqual(lock.clearCalls, 0)
        XCTAssertTrue(store.current.registrationLockOn, "the stored lock is untouched")
    }

    func testPhoneModeKeepsTheRegistrationLockRowAndOpensItsSheet() {
        let (model, _) = makeModel(mode: .phone)
        XCTAssertTrue(model.sections.flatMap(\.rows).contains { $0.kind == .registrationLock })
        model.registrationLockTapped()
        XCTAssertTrue(model.isEditingPin)
    }
}
