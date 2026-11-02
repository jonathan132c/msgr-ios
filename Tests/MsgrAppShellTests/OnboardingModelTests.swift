import Foundation
import MsgrAPI
@testable import MsgrAppShell
import MsgrCore
import MsgrSettingsFeature
import MsgrStorage
import XCTest

/// MSGR-4.19-IOS: the launch routing rule, the username step's availability-gated Next (and no Skip), the skippable
/// profile and find contacts steps, and completion persisting before the shell is handed back to the tabs.
@MainActor
final class OnboardingModelTests: XCTestCase {
    private var fixture: ShellFixture?

    override func tearDown() async throws {
        fixture?.remove()
        fixture = nil
    }

    // MARK: - Routing

    func testOnlyAnAccountWithNoUsernameAndNoCompletionIsOnboarded() throws {
        let username = try XCTUnwrap(Username("mara.42"))
        XCTAssertEqual(OnboardingStatus.decide(username: nil, onboardingComplete: false), .needed)
        XCTAssertEqual(OnboardingStatus.decide(username: username, onboardingComplete: false), .notNeeded)
        XCTAssertEqual(OnboardingStatus.decide(username: nil, onboardingComplete: true), .notNeeded)
        XCTAssertEqual(OnboardingStatus.decide(username: username, onboardingComplete: true), .notNeeded)
    }

    func testTheStoredRowDecidesTheRoute() throws {
        let fixture = try ShellFixture()
        self.fixture = fixture
        let preferences = PreferencesStore(database: fixture.database)
        XCTAssertEqual(OnboardingStatus.read(from: fixture.launch), .needed, "a new registration is onboarded")

        try preferences.writeUsername(Username("mara.42"))
        XCTAssertEqual(OnboardingStatus.read(from: fixture.launch), .notNeeded, "a username alone skips it")

        try preferences.writeUsername(nil)
        try preferences.writeOnboardingComplete(true)
        XCTAssertEqual(OnboardingStatus.read(from: fixture.launch), .notNeeded, "a finished onboarding skips it")
    }

    // The gate's routing and launch memo: OnboardingGateTests.

    // MARK: - Username step

    func testTheUsernameStepHasNoSkipAndNextStartsDisabled() async {
        let (model, parts) = Self.model()
        XCTAssertEqual(model.step, .username)
        XCTAssertFalse(model.canSkip)
        XCTAssertFalse(model.canAdvance, "Next was enabled on an empty field")

        model.skip()
        await model.checkAvailability()
        XCTAssertEqual(model.step, .username, "the username step was skipped")
        XCTAssertEqual(parts.manager.reserved, [], "an empty field reached the server")
    }

    func testAnUnavailableNameKeepsNextDisabled() async {
        let (model, _) = Self.model()
        model.nicknameEntry = ScriptedUsernameManager.unavailable
        await model.checkAvailability()

        XCTAssertFalse(model.canAdvance)
        XCTAssertEqual(model.failure, .unavailable)
        await model.next()
        XCTAssertEqual(model.step, .username)
    }

    func testANameTheRuleRefusesNeverLeavesTheDevice() async {
        let (model, parts) = Self.model()
        model.nicknameEntry = "ab"
        await model.checkAvailability()

        XCTAssertEqual(model.failure, .invalidNickname)
        XCTAssertFalse(model.canAdvance)
        XCTAssertEqual(parts.manager.reserved, [])
    }

    func testAnAvailableNameEnablesNextAndEditingDisablesItAgain() async {
        let (model, _) = Self.model()
        model.nicknameEntry = "mara"
        await model.checkAvailability()
        XCTAssertTrue(model.canAdvance, "an available name did not enable Next")
        XCTAssertEqual(model.suffix, ".42")
        XCTAssertNil(model.failure)

        model.nicknameEntry = "marab"
        XCTAssertFalse(model.canAdvance, "editing kept the old reservation")
        XCTAssertEqual(model.suffix, "")
    }

    func testAnAnswerForAnEditedEntryIsIgnored() async {
        let manager = ScriptedUsernameManager(gated: true)
        let (model, _) = Self.model(manager: manager)
        model.nicknameEntry = "mara"
        let check = Task { await model.checkAvailability() }
        await manager.waitForReserve()
        model.nicknameEntry = "taken"
        manager.release()
        await check.value

        XCTAssertNil(model.pending, "a late reservation was applied to a different entry")
        XCTAssertFalse(model.canAdvance)
    }

    /// Return pressed inside the typing pause: the debounced check that wakes while the first reserve is still in
    /// flight sends no second reserve for the same entry, and the first answer is kept.
    func testASecondCheckWhileTheFirstIsInFlightSendsNoSecondReserve() async {
        let manager = ScriptedUsernameManager(gated: true)
        let (model, _) = Self.model(manager: manager)
        model.nicknameEntry = "mara"
        let first = Task { await model.checkAvailability() }
        await manager.waitForReserve()
        manager.release()
        await model.checkAvailability()
        await first.value

        XCTAssertEqual(manager.reserved, ["mara"], "one entry was reserved twice")
        XCTAssertEqual(model.pending?.username.value, "mara.42", "the first reserve's answer was dropped")
        XCTAssertTrue(model.canAdvance)
    }

    func testNextConfirmsAndStoresTheUsernameBeforeMovingOn() async {
        let log = CompletionLog()
        let (model, parts) = Self.model(onUsernameChanged: { log.usernames.append($0) })
        model.nicknameEntry = "mara"
        await model.checkAvailability()
        await model.next()

        XCTAssertEqual(model.step, .profile)
        XCTAssertEqual(parts.manager.confirmed.map(\.value), ["mara.42"])
        XCTAssertEqual(parts.store.saved.map { $0?.value }, ["mara.42"])
        XCTAssertEqual(log.usernames.map(\.value), ["mara.42"])
    }

    func testAFailedLocalSaveStaysAndNextRetriesOnlyTheSave() async {
        let store = RecordingUsernameStore(failures: 1)
        let (model, parts) = Self.model(store: store)
        model.nicknameEntry = "mara"
        await model.checkAvailability()
        await model.next()
        XCTAssertEqual(model.step, .username)
        XCTAssertEqual(model.failure, .couldNotSave)
        XCTAssertTrue(model.canAdvance)

        await model.next()
        XCTAssertEqual(model.step, .profile)
        XCTAssertEqual(parts.manager.confirmed.count, 1, "the retry confirmed on the server again")
    }

    // MARK: - Skips and completion

    func testSkippingBothStepsCompletesWithOnlyTheUsername() async {
        let log = CompletionLog()
        let (model, parts) = Self.model(onFinished: { log.count += 1 })
        model.nicknameEntry = "mara"
        await model.checkAvailability()
        await model.next()

        XCTAssertTrue(model.canSkip, "profile setup has no Skip")
        model.skip()
        XCTAssertEqual(model.step, .findContacts)
        XCTAssertTrue(model.canSkip, "find contacts has no Skip")
        model.skip()

        XCTAssertEqual(model.step, .done)
        XCTAssertEqual(log.count, 1, "the shell was not handed back exactly once")
        XCTAssertEqual(parts.completions.count, 1, "completion was not persisted exactly once")
        XCTAssertEqual(parts.store.saved.map { $0?.value }, ["mara.42"])
        XCTAssertEqual(parts.editor.saves, [], "skipping profile setup wrote a profile")
    }

    func testOnlyProfileAndFindContactsGoBackAndBackWritesNothing() async {
        let log = CompletionLog()
        let (model, parts) = Self.model(onFinished: { log.count += 1 })
        XCTAssertFalse(model.canGoBack, "the username step offers a way back")
        model.back()
        XCTAssertEqual(model.step, .username)

        model.nicknameEntry = "mara"
        await model.checkAvailability()
        await model.next()
        XCTAssertEqual(model.step, .profile)
        XCTAssertTrue(model.canGoBack, "profile setup has no Back")
        model.skip()
        XCTAssertEqual(model.step, .findContacts)
        XCTAssertTrue(model.canGoBack, "find contacts has no Back")

        model.back()
        XCTAssertEqual(model.step, .profile, "Back from find contacts did not return to profile setup")
        model.back()
        XCTAssertEqual(model.step, .username, "Back from profile setup did not return to the username step")
        XCTAssertEqual(model.confirmed?.value, "mara.42", "going back dropped the confirmed username")
        XCTAssertTrue(model.canAdvance, "the confirmed username no longer lets Next move on")

        await model.next()
        XCTAssertEqual(model.step, .profile)
        XCTAssertEqual(parts.manager.confirmed.count, 1, "Next after Back confirmed on the server again")
        XCTAssertEqual(parts.completions.count, 0, "Back finished onboarding")
        XCTAssertEqual(log.count, 0)
        XCTAssertEqual(parts.editor.saves, [], "Back wrote a profile")
    }

    func testFillingInTheProfileSavesItAndMovesOn() async {
        let (model, parts) = Self.model()
        model.nicknameEntry = "mara"
        await model.checkAvailability()
        await model.next()
        await model.profile.load()
        model.profile.name = "Mara"
        await model.next()

        XCTAssertEqual(model.step, .findContacts)
        XCTAssertEqual(parts.editor.saves.map(\.name), ["Mara"])
        await model.next()
        XCTAssertEqual(model.step, .done)
        XCTAssertEqual(parts.completions.count, 1)
    }

    /// Skip, then Back: profile setup appears again, and what was typed survives instead of being reloaded over.
    func testProfileSetupLoadsOnceSoComingBackKeepsTheTypedText() async {
        let editor = RecordingProfileEditor(stored: EditableProfile(name: "Stored", about: "", avatar: nil))
        let (model, _) = Self.model(editor: editor)
        model.nicknameEntry = "mara"
        await model.checkAvailability()
        await model.next()

        await model.loadProfile()
        XCTAssertEqual(model.profile.name, "Stored")
        model.profile.name = "Mara"
        model.skip()
        model.back()
        await model.loadProfile()

        XCTAssertEqual(model.profile.name, "Mara", "returning to profile setup replaced the typed name")
        XCTAssertEqual(editor.loads, 1, "profile setup reloaded on every appearance")
    }

    func testAFailedCompletionWriteFailsLoudlyAndStays() async {
        let log = CompletionLog()
        let (model, _) = Self.model(completionFails: true, onFinished: { log.count += 1 })
        model.nicknameEntry = "mara"
        await model.checkAvailability()
        await model.next()
        model.skip()
        model.skip()

        XCTAssertEqual(model.step, .findContacts)
        XCTAssertEqual(model.failure, .couldNotFinish)
        XCTAssertEqual(log.count, 0, "the tabs showed although completion was not stored")
    }

    // MARK: - Helpers

    struct Parts {
        let manager: ScriptedUsernameManager
        let store: RecordingUsernameStore
        let editor: RecordingProfileEditor
        let completions: CompletionLog
    }

    /// Main-actor state the test closures record into.
    @MainActor
    final class CompletionLog {
        var count = 0
        var usernames: [Username] = []
        var finish: (@MainActor () -> Void)?
    }

    static func model(
        manager: ScriptedUsernameManager = ScriptedUsernameManager(),
        store: RecordingUsernameStore = RecordingUsernameStore(),
        editor: RecordingProfileEditor = RecordingProfileEditor(),
        completionFails: Bool = false,
        onUsernameChanged: @escaping @MainActor (Username) -> Void = { _ in },
        onFinished: @escaping @MainActor () -> Void = {}
    ) -> (model: OnboardingModel, parts: Parts) {
        let completions = CompletionLog()
        let model = OnboardingModel(
            manager: manager,
            store: store,
            profile: ProfileModel(editor: editor),
            findContacts: nil,
            markComplete: {
                if completionFails {
                    throw MsgrStorageError.writeFailed
                }
                completions.count += 1
            },
            onUsernameChanged: onUsernameChanged,
            onFinished: onFinished,
            pause: { _ in }
        )
        return (model, Parts(manager: manager, store: store, editor: editor, completions: completions))
    }
}
