import Foundation
@testable import MsgrAppShell
@testable import MsgrStorage
@testable import MsgrStoriesFeature
import XCTest

/// MSGR-23.12-IOS: watching a story is local. Through the production seams over a stubbed relay (the only protocol of
/// every session the viewer could use), showing a story marks it viewed in the encrypted store and nothing — no
/// receipt, no sync, no envelope of any kind — reaches the relay. Also pins Go to chat's wiring to the author's 1:1.
@MainActor
final class StoryViewerPrivacyTests: XCTestCase {
    func testShowingAStoryMarksItViewedAndSubmitsNoEnvelope() async throws {
        let shell = try StoryViewerShell()
        defer { shell.remove() }
        let stories = await shell.stories()
        defer { stories.stop() }
        let viewer = try await shell.open("Mara Okafor", in: stories)
        XCTAssertEqual(viewer.current?.body, StoriesFixture.tomatoes)
        await viewer.viewedWrite?.value
        let shown = try shell.store.records().first { $0.content.body == StoriesFixture.tomatoes }
        XCTAssertEqual(shown?.viewed, true, "the shown story is marked viewed locally")

        viewer.next()
        await StoryViewerShell.wait("the third story showed") { viewer.index == 2 }
        await viewer.viewedWrite?.value
        XCTAssertTrue(try shell.store.records().filter { $0.authorAci == StoriesFixture.mara }.allSatisfy(\.viewed))
        XCTAssertEqual(
            shell.fixture.server.requests("PUT /v1/messages/\(StoriesFixture.mara)").count, 0,
            "no envelope went to the author"
        )
        XCTAssertTrue(shell.fixture.server.requests.isEmpty, "viewing reached the relay")
    }

    func testGoToChatOpensTheAuthorsExistingOneToOneConversation() async throws {
        let shell = try StoryViewerShell()
        defer { shell.remove() }
        let stories = await shell.stories()
        defer { stories.stop() }
        let mara = try XCTUnwrap(shell.store.directConversationID(authorAci: StoriesFixture.mara))
        let viewer = try await shell.open("Mara Okafor", in: stories)
        _ = StoryChatRoute.shared.consume()
        viewer.goToChat()
        XCTAssertNil(stories.viewer, "Go to chat closes the viewer")
        XCTAssertTrue(stories.isViewerOnScreen, "the cover is still leaving; the tab waits for it before pushing")
        stories.viewerDidDisappear()
        XCTAssertFalse(stories.isViewerOnScreen)
        await StoryViewerShell.wait("the route names Mara's conversation") {
            StoryChatRoute.shared.pendingConversationID == mara
        }
        XCTAssertEqual(StoryChatRoute.shared.consume(), mara)
        XCTAssertNil(StoryChatRoute.shared.pendingConversationID)
        XCTAssertTrue(shell.fixture.server.requests.isEmpty)
    }
}
