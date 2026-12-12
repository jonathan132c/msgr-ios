import Foundation
@testable import MsgrAppShell
import MsgrCore
@testable import MsgrSettingsFeature
import XCTest

/// MSGR-32.7-IOS AC2: the regular-width Settings split's Privacy detail is built from the SAME `PrivacySettingsModel`
/// the compact phone screen receives, so a change made in the detail is the change the phone screen reads — never a
/// second model over the same store.
@MainActor
final class SettingsSplitPrivacyTests: XCTestCase {
    /// An in-memory store that records every save.
    private final class RecordingPreferences: PrivacyPreferencesStoring, @unchecked Sendable {
        private let lock = NSLock()
        private var stored = PrivacyPreferences.defaults
        private var saved: [PrivacyPreferences] = []

        var saves: [PrivacyPreferences] {
            lock.withLock { saved }
        }

        func load() throws -> PrivacyPreferences {
            lock.withLock { stored }
        }

        func save(_ preferences: PrivacyPreferences) throws {
            lock.withLock {
                stored = preferences
                saved.append(preferences)
            }
        }

        func loadDiscoverabilityChoice() throws -> FindByNumber? {
            nil
        }

        func saveDiscoverabilityChoice(_: FindByNumber) throws {}
        func markDiscoverabilitySynced(_: FindByNumber) throws {}
    }

    private struct NoRegistrationLock: RegistrationLockSetting {
        func set(pin _: RegistrationLockPin) async throws {}
        func clear() async throws {}
    }

    private func makeModel(store: RecordingPreferences) -> PrivacySettingsModel {
        PrivacySettingsModel(
            accountMode: .phone,
            store: store,
            registrationLock: NoRegistrationLock(),
            appLock: nil,
            account: AccountSummary(username: nil, linkedDevices: nil, backupState: .off)
        )
    }

    func testTheDetailsPrivacyScreenIsBuiltOverTheShellsOnePrivacyModel() {
        let model = makeModel(store: RecordingPreferences())
        let destinations = ShellDestinations(privacy: model)
        let screen = SettingsSplitDetail.routeScreen(
            .privacy, destinations: destinations, push: { _ in }, pop: {}
        )
        XCTAssertTrue(screen.privacy === model, "the detail must not build a second PrivacySettingsModel")
    }

    func testThePhoneScreenAndTheDetailShareOneModel() {
        let model = makeModel(store: RecordingPreferences())
        let phone = SettingsView(privacy: model)
        let detail = SettingsSplitDetail.routeScreen(
            .privacy, destinations: ShellDestinations(privacy: model), push: { _ in }, pop: {}
        )
        XCTAssertTrue(phone.privacyModel === model)
        XCTAssertTrue(detail.privacy === phone.privacyModel)
    }

    func testReadReceiptsToggledInTheDetailIsStoredAndSeenByThePhoneScreen() throws {
        let store = RecordingPreferences()
        let model = makeModel(store: store)
        let phone = SettingsView(privacy: model)
        let detail = SettingsSplitDetail.routeScreen(
            .privacy, destinations: ShellDestinations(privacy: model), push: { _ in }, pop: {}
        )
        let detailModel = try XCTUnwrap(detail.privacy)
        let phoneModel = try XCTUnwrap(phone.privacyModel)
        XCTAssertTrue(phoneModel.preferences.readReceipts, "Read receipts start on")

        // The call PrivacyToggleRow's binding makes for `.readReceipts`.
        detailModel.setReadReceipts(false)

        XCTAssertFalse(detailModel.preferences.readReceipts)
        XCTAssertEqual(store.saves.count, 1)
        XCTAssertEqual(store.saves.last?.readReceipts, false)
        XCTAssertFalse(phoneModel.preferences.readReceipts, "the phone screen reads the change without a reload")
        XCTAssertEqual(
            phoneModel.sections.flatMap(\.rows).first { $0.kind == .readReceipts }?.valueText, "Off"
        )
    }
}
