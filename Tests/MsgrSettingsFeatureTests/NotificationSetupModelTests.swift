import Foundation
@testable import MsgrSettingsFeature
import XCTest

/// MSGR-2.9-IOS AC7: the user-invoked Notifications screen asks for alerts and sounds only while undetermined, offers
/// the Settings app (never a promised prompt) when denied, reports On without asking when authorized, and re-reads the
/// real status every time, so an upgraded account's choice is shown, never reset.
@MainActor
final class NotificationSetupModelTests: XCTestCase {
    private var settingsOpened = 0
    private var authorizedCalls = 0

    private func makeModel(_ authorizer: RecordingAuthorizer) -> NotificationSetupModel {
        NotificationSetupModel(
            authorizer: authorizer,
            openSettings: { [unowned self] in settingsOpened += 1 },
            onAuthorized: { [unowned self] in authorizedCalls += 1 }
        )
    }

    func testUndeterminedOffersTurnOnAndTheTapRequestsAlertsAndSoundsOnce() async {
        let authorizer = RecordingAuthorizer(.notDetermined)
        let model = makeModel(authorizer)
        await model.refresh()
        XCTAssertEqual(model.statusText, "Not set up")
        XCTAssertEqual(model.action, .turnOn)
        XCTAssertEqual(model.actionTitle, "Turn on notifications")
        XCTAssertEqual(authorizer.requestCount, 0, "reading the status must not prompt")

        await model.perform()

        XCTAssertEqual(authorizer.requestCount, 1)
        XCTAssertEqual(model.status, .authorized)
        XCTAssertEqual(model.statusText, "On")
        XCTAssertNil(model.action)
        XCTAssertEqual(authorizedCalls, 1, "a grant registers for the APNs token")
        await model.turnOn()
        XCTAssertEqual(authorizer.requestCount, 1, "no second prompt once decided")
    }

    func testDeniedOffersSettingsWithoutRequestingOrPromisingAPrompt() async {
        let authorizer = RecordingAuthorizer(.denied)
        let model = makeModel(authorizer)
        await model.refresh()

        XCTAssertEqual(model.statusText, "Off")
        XCTAssertEqual(model.action, .openSettings)
        XCTAssertEqual(model.actionTitle, "Open Settings")
        XCTAssertFalse(model.detail.lowercased().contains("prompt"))
        XCTAssertFalse(model.detail.lowercased().contains("ask you"))
        XCTAssertTrue(model.detail.contains("Settings"))
        await model.perform()
        await model.turnOn()
        XCTAssertEqual(settingsOpened, 1)
        XCTAssertEqual(authorizer.requestCount, 0, "denied must never call the request API")
    }

    func testAuthorizedReportsOnWithNoRequest() async {
        let authorizer = RecordingAuthorizer(.authorized)
        let model = makeModel(authorizer)
        await model.refresh()
        await model.perform()
        XCTAssertEqual(model.statusText, "On")
        XCTAssertNil(model.actionTitle)
        XCTAssertEqual(authorizer.requestCount, 0)
    }

    func testTheStatusIsReReadSoAChangeInSettingsIsShown() async {
        let authorizer = RecordingAuthorizer(.denied)
        let model = makeModel(authorizer)
        await model.refresh()
        authorizer.set(.authorized)
        await model.refresh()
        XCTAssertEqual(model.statusText, "On")
        XCTAssertEqual(authorizer.statusReads, 2)
        XCTAssertEqual(authorizer.requestCount, 0)
    }

    func testProvisionalAndEphemeralAreReportedHonestly() async {
        let provisional = makeModel(RecordingAuthorizer(.provisional))
        await provisional.refresh()
        XCTAssertEqual(provisional.statusText, "Delivered quietly")
        XCTAssertEqual(provisional.action, .openSettings)
        let ephemeral = makeModel(RecordingAuthorizer(.ephemeral))
        await ephemeral.refresh()
        XCTAssertEqual(ephemeral.statusText, "On for now")
        XCTAssertNil(ephemeral.action)
        let unread = makeModel(RecordingAuthorizer(.authorized))
        XCTAssertEqual(unread.statusText, "Checking…")
    }

    // MARK: - Show message text (MSGR-4.10-IOS)

    private func makeModel(previews: InMemoryMessagePreviews) -> NotificationSetupModel {
        NotificationSetupModel(authorizer: RecordingAuthorizer(.authorized), previews: previews, openSettings: {})
    }

    func testTheSwitchShowsTheStoredChoiceAndSavesEachChange() async {
        let previews = InMemoryMessagePreviews(true)
        let model = makeModel(previews: previews)
        await model.refresh()
        XCTAssertTrue(model.offersPreviewSetting)
        XCTAssertTrue(model.showsMessageText)
        XCTAssertTrue(model.detail.contains("what it says"))
        XCTAssertFalse(model.detail.contains("never what it says"), "the copy still promised generic notifications")

        model.setShowsMessageText(false)

        XCTAssertEqual(previews.saves, [false])
        XCTAssertFalse(previews.value)
        XCTAssertFalse(model.showsMessageText)
        XCTAssertTrue(model.detail.contains("\"New message\" — never what it says"))
        XCTAssertNil(model.previewFailure)
    }

    func testAFailedSaveRevertsTheSwitch() {
        let previews = InMemoryMessagePreviews(true)
        previews.failsSave = true
        let model = makeModel(previews: previews)

        model.setShowsMessageText(false)

        XCTAssertTrue(model.showsMessageText, "the switch shows a choice that is not stored")
        XCTAssertEqual(model.previewFailure, .couldNotSave)
        XCTAssertTrue(previews.value)
    }

    func testAnUnreadableChoiceShowsOff() {
        let previews = InMemoryMessagePreviews(true)
        previews.failsLoad = true
        let model = makeModel(previews: previews)

        XCTAssertFalse(model.showsMessageText, "an unreadable choice must never read as on")
        XCTAssertEqual(model.previewFailure, .couldNotLoad)
    }

    func testWithoutAStoreThereIsNoSwitchAndTheCopyIsGeneric() async {
        let model = makeModel(RecordingAuthorizer(.authorized))
        await model.refresh()
        XCTAssertFalse(model.offersPreviewSetting)
        XCTAssertFalse(model.showsMessageText)
        XCTAssertEqual(
            model.detail,
            "You will see when a message arrives: who it is from and \"New message\" — never what it says."
        )
    }
}

/// An in-memory `MessagePreviewStoring` that records every save and can be told to fail.
private final class InMemoryMessagePreviews: MessagePreviewStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Bool
    private var recorded: [Bool] = []
    private var loadFails = false
    private var saveFails = false

    init(_ value: Bool) {
        stored = value
    }

    var value: Bool {
        lock.withLock { stored }
    }

    var saves: [Bool] {
        lock.withLock { recorded }
    }

    var failsLoad: Bool {
        get { lock.withLock { loadFails } }
        set { lock.withLock { loadFails = newValue } }
    }

    var failsSave: Bool {
        get { lock.withLock { saveFails } }
        set { lock.withLock { saveFails = newValue } }
    }

    func loadMessagePreviews() throws -> Bool {
        try lock.withLock {
            if loadFails {
                throw CocoaError(.fileReadUnknown)
            }
            return stored
        }
    }

    func saveMessagePreviews(_ isOn: Bool) throws {
        try lock.withLock {
            if saveFails {
                throw CocoaError(.fileWriteUnknown)
            }
            stored = isOn
            recorded.append(isOn)
        }
    }
}
