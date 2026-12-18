import MsgrCore
@testable import MsgrSettingsFeature
import XCTest

/// MSGR-33.7-IOS AC2 (the setting leg): Block screenshots tells the shell's `ScreenshotFlagPublishing` seam once, and
/// only AFTER the new value was stored — a save the store refused (the switch reverts) publishes nothing, and neither
/// does a switch that did not change.
@MainActor
final class PrivacySettingsScreenshotFlagTests: XCTestCase {
    private final class RecordingPublisher: ScreenshotFlagPublishing, @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0

        var calls: Int {
            lock.lock()
            defer { lock.unlock() }
            return count
        }

        func publish() {
            lock.lock()
            defer { lock.unlock() }
            count += 1
        }
    }

    private func makeModel(
        store: InMemoryPreferences,
        publisher: RecordingPublisher?
    ) -> PrivacySettingsModel {
        PrivacySettingsModel(
            accountMode: .phone,
            store: store,
            registrationLock: RecordingRegistrationLock(),
            appLock: nil,
            screenshotFlag: publisher
        )
    }

    func testAStoredChangePublishesOnceEachWay() {
        let store = InMemoryPreferences()
        let publisher = RecordingPublisher()
        let model = makeModel(store: store, publisher: publisher)

        model.setBlockScreenshots(false)
        XCTAssertFalse(store.current.blockScreenshots)
        XCTAssertEqual(publisher.calls, 1, "turning Block screenshots off publishes")

        model.setBlockScreenshots(true)
        XCTAssertTrue(store.current.blockScreenshots)
        XCTAssertEqual(publisher.calls, 2, "turning it back on publishes again")
    }

    func testARevertedSavePublishesNothing() {
        let store = InMemoryPreferences()
        let publisher = RecordingPublisher()
        let model = makeModel(store: store, publisher: publisher)
        store.failSaves()

        model.setBlockScreenshots(false)

        XCTAssertTrue(model.preferences.blockScreenshots, "the switch reverted")
        XCTAssertEqual(model.failure, .couldNotSave)
        XCTAssertEqual(publisher.calls, 0, "a value the store refused was published")
    }

    func testAnUnchangedSwitchAndOtherSwitchesPublishNothing() {
        let publisher = RecordingPublisher()
        let model = makeModel(store: InMemoryPreferences(), publisher: publisher)

        model.setBlockScreenshots(true)
        model.setReadReceipts(false)
        model.setTypingIndicators(false)
        model.setStories(false)

        XCTAssertEqual(publisher.calls, 0)
    }

    func testWithoutASeamTheSwitchStillSaves() {
        let store = InMemoryPreferences()
        let model = makeModel(store: store, publisher: nil)
        model.setBlockScreenshots(false)
        XCTAssertFalse(store.current.blockScreenshots)
    }
}
