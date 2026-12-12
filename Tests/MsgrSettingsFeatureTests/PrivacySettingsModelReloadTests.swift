import Foundation
import MsgrCore
@testable import MsgrSettingsFeature
import XCTest

/// MSGR-32.13-IOS: `reload()` re-reads what a linked device's initial import wrote — also when no "Who can find me by
/// number" choice is stored on this device (the store answers nil), which must neither skip the reload nor read as a
/// choice.
@MainActor
final class PrivacySettingsModelReloadTests: XCTestCase {
    /// A store whose discoverability choice is a settable optional, like the shell's cache.
    private final class ChoiceStore: PrivacyPreferencesStoring, @unchecked Sendable {
        private let lock = NSLock()
        private var stored: PrivacyPreferences
        private var choice: FindByNumber?

        init(_ preferences: PrivacyPreferences, choice: FindByNumber?) {
            stored = preferences
            self.choice = choice
        }

        func replace(_ preferences: PrivacyPreferences, choice: FindByNumber?) {
            lock.withLock {
                stored = preferences
                self.choice = choice
            }
        }

        func load() throws -> PrivacyPreferences {
            lock.withLock { stored }
        }

        func save(_ preferences: PrivacyPreferences) throws {
            lock.withLock { stored = preferences }
        }

        func loadDiscoverabilityChoice() throws -> FindByNumber? {
            lock.withLock { choice }
        }
    }

    func testReloadAppliesImportedPreferencesWhenNoDiscoverabilityChoiceIsStored() {
        let store = ChoiceStore(.defaults, choice: nil)
        let model = PrivacySettingsModel(
            accountMode: .phone, store: store, registrationLock: RecordingRegistrationLock(), appLock: nil
        )
        XCTAssertTrue(model.preferences.readReceipts)
        var imported = PrivacyPreferences.defaults
        imported.readReceipts = false
        store.replace(imported, choice: nil)

        model.reload()

        XCTAssertFalse(model.preferences.readReceipts, "the import was not re-read without a stored choice")
        XCTAssertFalse(model.hasDiscoverabilityChoice)
    }

    func testReloadPicksUpAChoiceTheImportStored() {
        let store = ChoiceStore(.defaults, choice: nil)
        let model = PrivacySettingsModel(
            accountMode: .phone, store: store, registrationLock: RecordingRegistrationLock(), appLock: nil
        )
        XCTAssertFalse(model.hasDiscoverabilityChoice)
        store.replace(.defaults, choice: PrivacyPreferences.defaults.findByNumber)

        model.reload()

        XCTAssertTrue(model.hasDiscoverabilityChoice)
    }
}
