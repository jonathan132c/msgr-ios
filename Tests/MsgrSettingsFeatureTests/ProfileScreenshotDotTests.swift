import Foundation
@testable import MsgrSettingsFeature
import XCTest

/// MSGR-33.7-IOS: Settings > Profile's own avatar draws the warning dot from the seam's observed flag, and follows a
/// change to it while the screen stays open — no second `load()`.
@MainActor
final class ProfileScreenshotDotTests: XCTestCase {
    /// Serves the stored flag as a stream the test drives, as the store's observation would on each committed change.
    private final class FlagEditor: ProfileEditing, @unchecked Sendable {
        let flags: AsyncThrowingStream<Bool, any Error>
        let flag: AsyncThrowingStream<Bool, any Error>.Continuation
        private let lock = NSLock()
        private var loads = 0

        init() {
            (flags, flag) = AsyncThrowingStream<Bool, any Error>.makeStream()
        }

        var loadCount: Int {
            lock.withLock { loads }
        }

        func load() async throws -> EditableProfile {
            lock.withLock { loads += 1 }
            return .empty
        }

        func save(_: EditableProfile) async throws(ProfileEditFailure) -> ProfileSaveResult {
            .uploaded
        }

        func screenshotsAllowedUpdates() async throws -> AsyncThrowingStream<Bool, any Error> {
            flags
        }
    }

    func testTheOwnAvatarFollowsTheStoredFlagWhileTheScreenIsOpen() async {
        let editor = FlagEditor()
        let model = ProfileModel(editor: editor)
        await model.load()
        let observing = Task { await model.observeScreenshotsAllowed() }
        defer { observing.cancel() }
        XCTAssertFalse(model.screenshotsAllowed, "nothing observed yet")

        editor.flag.yield(true)
        await waitUntil("the dot appears") { model.screenshotsAllowed }
        editor.flag.yield(false)
        await waitUntil("the dot goes") { !model.screenshotsAllowed }
        editor.flag.yield(true)
        await waitUntil("the dot returns") { model.screenshotsAllowed }
        XCTAssertEqual(editor.loadCount, 1, "every change arrived without reloading the screen")
    }

    func testAFailedObservationShowsNoDot() async {
        let editor = FlagEditor()
        let model = ProfileModel(editor: editor)
        let observing = Task { await model.observeScreenshotsAllowed() }
        editor.flag.yield(true)
        await waitUntil("the dot appears") { model.screenshotsAllowed }
        editor.flag.finish(throwing: URLError(.cannotOpenFile))
        await observing.value
        XCTAssertFalse(model.screenshotsAllowed, "unreadable is no dot, never the last value")
    }

    func testAnEditorWithoutTheFlagShowsNoDot() async {
        let model = ProfileModel(editor: RecordingProfileEditor())
        await model.load()
        await model.observeScreenshotsAllowed()
        XCTAssertFalse(model.screenshotsAllowed)
    }
}
