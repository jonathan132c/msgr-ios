import MsgrCore
@testable import MsgrSettingsFeature
import XCTest

/// MSGR-23.3-IOS: after a failed load the screen reads Stories Off (fail closed), but that fallback is never written
/// back — a whole-struct save would store Stories Off and clear every story the user never chose to delete.
@MainActor
final class PrivacySettingsLoadFailureTests: XCTestCase {
    func testAFailedLoadNeverWritesTheFallbackOnAnUnrelatedToggle() {
        let store = InMemoryPreferences()
        store.failLoads()
        let model = PrivacySettingsModel(
            accountMode: .phone, store: store, registrationLock: RecordingRegistrationLock(), appLock: nil
        )
        XCTAssertFalse(model.preferences.stories)
        XCTAssertEqual(model.failure, .couldNotLoad)

        model.setTypingIndicators(false)

        XCTAssertTrue(store.saved.isEmpty)
        XCTAssertTrue(store.current.stories)
        XCTAssertTrue(model.preferences.typingIndicators)
        XCTAssertEqual(model.failure, .couldNotLoad)
    }
}
