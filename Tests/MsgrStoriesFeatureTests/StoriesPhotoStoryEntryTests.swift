@testable import MsgrStoriesFeature
import XCTest

/// MSGR-31.10-IOS: the Stories header's New photo story. Wired by the shell, it opens the camera (`onPhotoStory`) and
/// opens no composer; without the wiring (macOS, previews) it still opens the composer on Photo.
@MainActor
final class StoriesPhotoStoryEntryTests: XCTestCase {
    func testNewPhotoStoryCallsTheShellsCameraInsteadOfTheComposer() {
        let stories = StoriesModel(makeStore: { throw StoryPostFailure.unavailable })
        let taps = Taps()
        let view = StoriesView(model: stories, onPhotoStory: { taps.count += 1 })

        view.newPhotoStory()

        XCTAssertEqual(taps.count, 1, "New photo story did not open the camera")
        XCTAssertNil(stories.composer, "New photo story opened the composer although the camera is wired")
    }

    func testWithoutTheCameraNewPhotoStoryOpensTheComposerOnPhoto() {
        let stories = StoriesModel(makeStore: { throw StoryPostFailure.unavailable })
        let view = StoriesView(model: stories)

        view.newPhotoStory()

        XCTAssertEqual(stories.composer?.tab, .photo)
    }
}

/// Counts the shell camera's opens.
@MainActor
private final class Taps {
    var count = 0
}
