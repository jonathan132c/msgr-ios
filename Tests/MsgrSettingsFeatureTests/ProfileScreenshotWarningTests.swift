import Foundation
@testable import MsgrSettingsFeature
import XCTest

/// MSGR-33.7-IOS: the own profile's avatar carries the warning dot exactly when the shell says this account allows
/// screenshots (the primary device's Block screenshots off). It is read apart from the stored profile, so it is never
/// an unsaved edit, and an editor that does not say gets none.
@MainActor
final class ProfileScreenshotWarningTests: XCTestCase {
    private struct Editor: ProfileEditing {
        let allows: Bool

        func load() async throws -> EditableProfile {
            EditableProfile(name: "Mara", about: "", avatar: nil)
        }

        func save(_: EditableProfile) async throws(ProfileEditFailure) -> ProfileSaveResult {
            .uploaded
        }

        func allowsScreenshots() async -> Bool {
            allows
        }
    }

    /// An editor that implements only the original two requirements.
    private struct LegacyEditor: ProfileEditing {
        func load() async throws -> EditableProfile {
            .empty
        }

        func save(_: EditableProfile) async throws(ProfileEditFailure) -> ProfileSaveResult {
            .uploaded
        }
    }

    func testTheOwnAvatarCarriesTheDotOnlyWhenTheShellSaysSo() async {
        let allowed = ProfileModel(editor: Editor(allows: true))
        let blocked = ProfileModel(editor: Editor(allows: false))
        XCTAssertFalse(allowed.allowsScreenshots, "nothing is known before the load")

        await allowed.load()
        await blocked.load()

        XCTAssertTrue(allowed.allowsScreenshots)
        XCTAssertFalse(blocked.allowsScreenshots)
        XCTAssertFalse(allowed.hasChanges, "the dot is not an unsaved edit")
        XCTAssertFalse(allowed.canSave)
    }

    func testAnEditorThatDoesNotSayShowsNone() async {
        let model = ProfileModel(editor: LegacyEditor())
        await model.load()
        XCTAssertFalse(model.allowsScreenshots)
    }

    /// An editor whose setting changes while the screen is up: each scripted value is relayed, then `onRelayed` runs.
    private final class ChangingEditor: ProfileEditing, @unchecked Sendable {
        let values: AsyncStream<Bool>
        let onRelayed: @Sendable () -> Void

        init(values: AsyncStream<Bool>, onRelayed: @escaping @Sendable () -> Void) {
            self.values = values
            self.onRelayed = onRelayed
        }

        func load() async throws -> EditableProfile {
            EditableProfile(name: "Mara", about: "", avatar: nil)
        }

        func save(_: EditableProfile) async throws(ProfileEditFailure) -> ProfileSaveResult {
            .uploaded
        }

        func observeAllowsScreenshots(_ update: @MainActor @Sendable (Bool) -> Void) async {
            for await value in values {
                await update(value)
                onRelayed()
            }
        }
    }

    /// The own dot follows a setting change made while the Profile screen is up, without reopening it. Red against a
    /// model that reads the flag only in `load()`.
    func testTheOwnDotFollowsASettingChangeWithoutReopening() async {
        let (values, continuation) = AsyncStream.makeStream(of: Bool.self)
        let shown = expectation(description: "the dot appeared")
        let hidden = expectation(description: "the dot went away")
        let relays = RelayCounter(expectations: [shown, hidden])
        let model = ProfileModel(editor: ChangingEditor(values: values) { relays.next() })
        await model.load()
        XCTAssertFalse(model.allowsScreenshots)

        let observing = Task { await model.observeScreenshotFlag() }
        continuation.yield(true)
        await fulfillment(of: [shown], timeout: 5)
        XCTAssertTrue(model.allowsScreenshots)
        continuation.yield(false)
        await fulfillment(of: [hidden], timeout: 5)
        XCTAssertFalse(model.allowsScreenshots)
        XCTAssertFalse(model.hasChanges, "the dot is not an unsaved edit")

        continuation.finish()
        await observing.value
    }
}

/// Fulfils its expectations one per call, in order.
private final class RelayCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [XCTestExpectation]

    init(expectations: [XCTestExpectation]) {
        pending = expectations
    }

    func next() {
        let expectation: XCTestExpectation? = lock.withLock { pending.isEmpty ? nil : pending.removeFirst() }
        expectation?.fulfill()
    }
}
