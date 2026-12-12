import Foundation
import MsgrCore
@testable import MsgrSettingsFeature
import XCTest

/// An in-memory `InAppSoundsStoring`: nil reads as unreadable (the load throws); records every save and can be told
/// to fail.
private final class InMemoryInAppSounds: InAppSoundsStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Bool?
    private var saves: [Bool] = []
    private var failing = false

    init(_ stored: Bool?) {
        self.stored = stored
    }

    var saved: [Bool] {
        lock.withLock { saves }
    }

    var current: Bool? {
        lock.withLock { stored }
    }

    func failSaves() {
        lock.withLock { failing = true }
    }

    func loadInAppSounds() throws -> Bool {
        try lock.withLock {
            guard let stored else { throw CocoaError(.fileReadUnknown) }
            return stored
        }
    }

    func saveInAppSounds(_ isOn: Bool) throws {
        try lock.withLock {
            if failing {
                throw CocoaError(.fileWriteUnknown)
            }
            stored = isOn
            saves.append(isOn)
        }
    }
}

/// MSGR-20.5-IOS: the Privacy screen's In-app sounds switch — its own row (label, exact footer, stable
/// identifiers) outside the screen's section rows, loaded from and saved through its own `InAppSoundsStoring`, reverted
/// with `.couldNotSave` when a save fails, and hidden where the shell wired no store.
@MainActor
final class InAppSoundsSettingTests: XCTestCase {
    private func makeModel(
        _ inAppSounds: InMemoryInAppSounds?,
        store: InMemoryPreferences = InMemoryPreferences()
    ) -> PrivacySettingsModel {
        PrivacySettingsModel(
            accountMode: .phone,
            store: store,
            registrationLock: RecordingRegistrationLock(),
            appLock: nil,
            inAppSounds: inAppSounds
        )
    }

    // MARK: - The row

    func testTheRowIsLabelledWithItsFooterAndStableIdentifiers() {
        let row = PrivacyRowPresenter.inAppSounds(isOn: true)

        XCTAssertEqual(row.label, "In-app sounds")
        XCTAssertEqual(row.footer, "Play a sound for messages you send and receive while the app is open")
        XCTAssertEqual(row.accessibilityIdentifier, "privacy-row-in-app-sounds")
        XCTAssertEqual(row.footerAccessibilityIdentifier, "privacy-row-in-app-sounds-footer")
        XCTAssertEqual(row.valueText, "On")
        XCTAssertEqual(PrivacyRowPresenter.inAppSounds(isOn: false).valueText, "Off")
    }

    /// The row is drawn after an existing section and is never one of the screen's fourteen section rows (the
    /// artboard's thirteen plus MSGR-23.3-IOS's Stories).
    func testTheFourteenSectionRowsAreUnchanged() {
        let sections = PrivacyRowPresenter.sections(preferences: .defaults, account: .unknown)
        let identifiers = sections.flatMap(\.rows).map(\.accessibilityIdentifier)

        XCTAssertEqual(identifiers.count, 14)
        XCTAssertFalse(identifiers.contains("privacy-row-in-app-sounds"))
        XCTAssertTrue(sections.map(\.id).contains(InAppSoundsRow.followsSection))
    }

    // MARK: - Load

    func testAFreshStoreReadsOn() {
        let model = makeModel(InMemoryInAppSounds(true))

        XCTAssertTrue(model.showsInAppSounds)
        XCTAssertTrue(model.inAppSoundsOn)
        XCTAssertEqual(model.inAppSoundsRow, InAppSoundsRow(isOn: true))
    }

    func testTheStoredChoiceIsLoaded() {
        let model = makeModel(InMemoryInAppSounds(false))

        XCTAssertFalse(model.inAppSoundsOn)
        XCTAssertEqual(model.inAppSoundsRow.valueText, "Off")
    }

    /// An unreadable choice reads Off — the cue gate is silent then too — without failing the screen's load.
    func testAnUnreadableChoiceReadsOffWithoutFailingTheScreen() {
        let model = makeModel(InMemoryInAppSounds(nil))

        XCTAssertFalse(model.inAppSoundsOn)
        XCTAssertNil(model.failure)
    }

    // MARK: - Save

    /// The switch saves through its own store at once, never through the Privacy preferences' `save`.
    func testTurningItOffSavesItOnItsOwn() {
        let inAppSounds = InMemoryInAppSounds(true)
        let store = InMemoryPreferences()
        let model = makeModel(inAppSounds, store: store)

        model.setInAppSounds(false)
        model.setInAppSounds(false)

        XCTAssertFalse(model.inAppSoundsOn)
        XCTAssertEqual(inAppSounds.saved, [false], "an unchanged value is not saved again")
        XCTAssertEqual(inAppSounds.current, false)
        XCTAssertTrue(store.saved.isEmpty, "In-app sounds went through the Privacy preferences' write")
        XCTAssertNil(model.failure)

        model.setInAppSounds(true)
        XCTAssertTrue(model.inAppSoundsOn)
        XCTAssertEqual(inAppSounds.saved, [false, true])
    }

    func testAFailedSaveRevertsAndReportsCouldNotSave() {
        let inAppSounds = InMemoryInAppSounds(true)
        inAppSounds.failSaves()
        let model = makeModel(inAppSounds)

        model.setInAppSounds(false)

        XCTAssertTrue(model.inAppSoundsOn, "the switch shows a choice that was not stored")
        XCTAssertEqual(model.failure, .couldNotSave)
        XCTAssertEqual(inAppSounds.current, true)
    }

    func testWithoutAStoreTheRowIsHidden() {
        let model = makeModel(nil)

        model.setInAppSounds(false)

        XCTAssertFalse(model.showsInAppSounds)
        XCTAssertTrue(model.inAppSoundsOn)
        XCTAssertNil(model.failure)
    }
}
