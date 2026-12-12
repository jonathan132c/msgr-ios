import MsgrCore
import MsgrSecurity
@testable import MsgrSettingsFeature
import XCTest

/// MSGR-4.8-IOS: every switch saves through the seam the moment it changes, a failed save reverts the screen, App lock
/// is refused without the device owner, and the PIN entries never outlive a submit or a dismiss.
@MainActor
final class PrivacySettingsModelTests: XCTestCase {
    private func makeModel(
        store: InMemoryPreferences = InMemoryPreferences(),
        lock: RecordingRegistrationLock = RecordingRegistrationLock(),
        appLock: AppLockController? = nil
    ) -> PrivacySettingsModel {
        PrivacySettingsModel(accountMode: .phone, store: store, registrationLock: lock, appLock: appLock)
    }

    func testStoriesSavesAndFailedSaveKeepsPreviousTabChoice() {
        let store = InMemoryPreferences()
        let model = makeModel(store: store)
        XCTAssertTrue(model.preferences.stories)
        model.setStories(false)
        XCTAssertFalse(store.current.stories)
        XCTAssertEqual(model.sections.flatMap(\.rows).first { $0.kind == .stories }?.valueText, "Off")
        store.failSaves()
        model.setStories(true)
        XCTAssertFalse(model.preferences.stories)
        XCTAssertEqual(model.failure, .couldNotSave)
    }

    func testEachSwitchSavesImmediately() {
        let store = InMemoryPreferences()
        let model = makeModel(store: store)

        model.setReadReceipts(false)
        model.setTypingIndicators(false)
        model.setBlockScreenshots(false)
        model.setAlwaysRelayCalls(true)
        model.setNumberVisibility(.everyone)

        XCTAssertEqual(store.saved.count, 5)
        XCTAssertEqual(store.current, PrivacyPreferences(
            readReceipts: false,
            typingIndicators: false,
            numberVisibility: .everyone,
            appLock: false,
            blockScreenshots: false,
            alwaysRelayCalls: true,
            registrationLockOn: false
        ))
        XCTAssertEqual(model.preferences, store.current)
    }

    /// MSGR-5.3-IOS: the Disappearing messages list saves the default timer through the same seam, and a refused save
    /// throws (so that screen puts its selection back) and leaves the row as it was.
    func testTheDefaultTimerSavesAndARefusalThrows() throws {
        let store = InMemoryPreferences()
        let model = makeModel(store: store)

        try model.setDefaultTimer(604_800)

        XCTAssertEqual(store.current.defaultTimerSeconds, 604_800)
        XCTAssertEqual(model.sections.flatMap(\.rows).first { $0.kind == .defaultTimer }?.valueText, "1 week")

        store.failSaves()
        XCTAssertThrowsError(try model.setDefaultTimer(30)) { error in
            XCTAssertEqual(error as? DefaultTimerNotSaved, DefaultTimerNotSaved())
        }
        XCTAssertEqual(model.preferences.defaultTimerSeconds, 604_800)
        XCTAssertEqual(model.failure, .couldNotSave)
    }

    /// MSGR-5.13-IOS: Generate link previews saves at once and a refused save reverts the switch.
    func testGenerateLinkPreviewsSavesAndARefusalReverts() {
        let store = InMemoryPreferences()
        let model = makeModel(store: store)

        model.setLinkPreviews(false)

        XCTAssertFalse(store.current.linkPreviews)
        XCTAssertEqual(model.sections.flatMap(\.rows).first { $0.kind == .linkPreviews }?.valueText, "Off")

        store.failSaves()
        model.setLinkPreviews(true)
        XCTAssertFalse(model.preferences.linkPreviews, "the screen shows a choice that was not stored")
        XCTAssertEqual(model.failure, .couldNotSave)
    }

    func testTheModelStartsFromTheStoredPreferences() {
        var stored = PrivacyPreferences.defaults
        stored.typingIndicators = false
        let model = makeModel(store: InMemoryPreferences(stored))
        XCTAssertFalse(model.preferences.typingIndicators)
        XCTAssertEqual(
            model.sections.flatMap(\.rows).first { $0.kind == .typingIndicators }?.content,
            .toggle(isOn: false)
        )
    }

    func testAFailedSaveRevertsTheSwitch() {
        let store = InMemoryPreferences()
        store.failSaves()
        let model = makeModel(store: store)

        model.setReadReceipts(false)

        XCTAssertTrue(model.preferences.readReceipts, "the screen shows a choice that was not stored")
        XCTAssertEqual(model.failure, .couldNotSave)
    }

    func testTurningAppLockOffNeedsTheOwner() async {
        let controller = AppLockController(enabled: true, authenticator: ScriptedAuthenticator(results: [false, true]))
        var stored = PrivacyPreferences.defaults
        stored.appLock = true
        let store = InMemoryPreferences(stored)
        let model = makeModel(store: store, appLock: controller)

        await model.setAppLock(false)
        XCTAssertTrue(model.preferences.appLock, "a failed evaluation turned App lock off")
        XCTAssertTrue(store.saved.isEmpty)

        await model.setAppLock(false)
        XCTAssertFalse(model.preferences.appLock)
        XCTAssertFalse(store.current.appLock)
        XCTAssertFalse(controller.isEnabled)
    }

    func testTurningAppLockOnNeedsADeviceThatCanAuthenticate() async {
        let unable = AppLockController(enabled: false, authenticator: ScriptedAuthenticator(available: false))
        let model = makeModel(appLock: unable)
        await model.setAppLock(true)
        XCTAssertFalse(model.preferences.appLock)

        let able = AppLockController(enabled: false, authenticator: ScriptedAuthenticator())
        let store = InMemoryPreferences()
        let enabled = makeModel(store: store, appLock: able)
        await enabled.setAppLock(true)
        XCTAssertTrue(enabled.preferences.appLock)
        XCTAssertTrue(store.current.appLock)
        XCTAssertTrue(able.isEnabled)
    }

    func testMismatchedPinsAreRefusedBeforeTheNetworkAndCleared() async {
        let lock = RecordingRegistrationLock()
        let model = makeModel(lock: lock)
        model.beginPinEntry()
        model.pinEntry = "123456"
        model.pinConfirmation = "123457"

        let set = await model.submitPin()

        XCTAssertFalse(set)
        XCTAssertEqual(model.failure, .pinMismatch)
        XCTAssertEqual(lock.setCalls, 0)
        XCTAssertEqual(model.pinEntry, "")
        XCTAssertEqual(model.pinConfirmation, "")
        XCTAssertFalse(model.preferences.registrationLockOn)
    }

    func testAShortPinIsRefusedBeforeTheNetwork() async {
        let lock = RecordingRegistrationLock()
        let model = makeModel(lock: lock)
        model.beginPinEntry()
        model.pinEntry = "12345"
        model.pinConfirmation = "12345"

        let set = await model.submitPin()

        XCTAssertFalse(set)
        XCTAssertEqual(model.failure, .pinTooShort)
        XCTAssertEqual(lock.setCalls, 0)
    }

    func testAFailedRequestKeepsThePreviousValue() async {
        let store = InMemoryPreferences()
        let model = makeModel(store: store, lock: RecordingRegistrationLock(fails: true))
        model.beginPinEntry()
        model.pinEntry = "123456"
        model.pinConfirmation = "123456"

        let set = await model.submitPin()

        XCTAssertFalse(set)
        XCTAssertEqual(model.failure, .couldNotSetPin)
        XCTAssertFalse(model.preferences.registrationLockOn)
        XCTAssertTrue(store.saved.isEmpty)
        XCTAssertEqual(model.pinEntry, "", "a failed submit kept the PIN")
    }

    func testDismissingTheSheetDropsThePin() {
        let model = makeModel()
        model.beginPinEntry()
        model.pinEntry = "123456"
        model.pinConfirmation = "12"

        model.endPinEntry()

        XCTAssertFalse(model.isEditingPin)
        XCTAssertEqual(model.pinEntry, "")
        XCTAssertEqual(model.pinConfirmation, "")
    }

    func testTheRowOffersChangeOrTurnOffOnlyWhenTheLockIsOn() {
        let off = makeModel()
        off.registrationLockTapped()
        XCTAssertTrue(off.isEditingPin)
        XCTAssertFalse(off.isChoosingRegistrationLockAction)

        var stored = PrivacyPreferences.defaults
        stored.registrationLockOn = true
        let on = makeModel(store: InMemoryPreferences(stored))
        on.registrationLockTapped()
        XCTAssertTrue(on.isChoosingRegistrationLockAction)
        XCTAssertFalse(on.isEditingPin)
    }

    // MARK: - Username row (MSGR-4.9-IOS)

    func testSetUsernameUpdatesTheUsernameRowAndClearsIt() throws {
        let model = makeModel()
        let row = { model.sections.flatMap(\.rows).first { $0.kind == .username }?.content }
        XCTAssertEqual(row(), .value("Not set", isUsername: false))

        try model.setUsername(XCTUnwrap(Username("rowan.42")))
        XCTAssertEqual(row(), .value("rowan.42", isUsername: true))
        XCTAssertEqual(model.account.username, "rowan.42")

        model.setUsername(nil)
        XCTAssertEqual(row(), .value("Not set", isUsername: false))
    }

    func testSetUsernameKeepsTheOtherAccountFacts() throws {
        let account = AccountSummary(
            username: nil,
            linkedDevices: LinkedDeviceCount(linked: 2, limit: 5),
            backupsOn: true
        )
        let model = PrivacySettingsModel(
            accountMode: .phone,
            store: InMemoryPreferences(),
            registrationLock: RecordingRegistrationLock(),
            appLock: nil,
            account: account
        )

        try model.setUsername(XCTUnwrap(Username("rowan.42")))

        XCTAssertEqual(
            model.account,
            AccountSummary(username: "rowan.42", linkedDevices: LinkedDeviceCount(linked: 2, limit: 5), backupsOn: true)
        )
    }

    // MARK: - Who can find me by number (MSGR-2.9-IOS AC6)

    func testNobodySendsExactlyByNumberFalseAndIsSyncedOnlyAfterTheServerAnswered() async {
        let store = SyncRecordingPreferences()
        let discoverability = RecordingDiscoverability()
        let model = PrivacySettingsModel(
            accountMode: .phone,
            store: store,
            registrationLock: RecordingRegistrationLock(),
            appLock: nil,
            discoverability: discoverability
        )

        let confirmed = await model.setFindByNumber(.nobody)

        XCTAssertTrue(confirmed)
        XCTAssertEqual(discoverability.requests, [false])
        XCTAssertEqual(store.current.findByNumber, .nobody)
        XCTAssertEqual(store.synced, [], "only the shared coordinator may acknowledge server state")
        XCTAssertEqual(store.current.numberVisibility, PrivacyPreferences.defaults.numberVisibility)
        XCTAssertEqual(model.sections.flatMap(\.rows).first { $0.kind == .findByNumber }?.valueText, "Nobody")
    }

    func testAFailedSendKeepsTheChoiceUnsyncedAndSaysItWillBeSentLater() async {
        let store = SyncRecordingPreferences()
        let discoverability = RecordingDiscoverability(failures: 1)
        let model = PrivacySettingsModel(
            accountMode: .phone,
            store: store,
            registrationLock: RecordingRegistrationLock(),
            appLock: nil,
            discoverability: discoverability
        )

        let first = await model.setFindByNumber(.nobody)
        XCTAssertFalse(first)
        XCTAssertEqual(store.current.findByNumber, .nobody, "the local choice is kept")
        XCTAssertEqual(store.synced, [], "marked synced without a 2xx")
        XCTAssertEqual(model.failure, .discoverabilityPending)

        let retried = await model.setFindByNumber(.nobody)
        XCTAssertTrue(retried)
        XCTAssertEqual(discoverability.requests, [false, false])
        XCTAssertEqual(store.synced, [], "only the shared coordinator may acknowledge server state")
        XCTAssertNil(model.failure)
    }

    func testPickingTheSameValueStillInvokesTheCoordinator() async {
        let discoverability = RecordingDiscoverability()
        let model = PrivacySettingsModel(
            accountMode: .phone,
            store: SyncRecordingPreferences(),
            registrationLock: RecordingRegistrationLock(),
            appLock: nil,
            discoverability: discoverability
        )
        _ = await model.setFindByNumber(.everyone)
        XCTAssertEqual(discoverability.requests, [true])
    }
}
