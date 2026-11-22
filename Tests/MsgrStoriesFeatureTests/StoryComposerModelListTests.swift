import MsgrStorage
@testable import MsgrStoriesFeature
import XCTest

/// MSGR-23.16-IOS: the composer's Send to › a custom list off the simulator — selection only of listed lists, the
/// vanished-list fallback, a failed post keeping the selection, and New custom list saving through the editor.
@MainActor
final class StoryComposerModelListTests: XCTestCase {
    /// Records every post (failing while `failing` is set), answers `lists` (nil throws) and stores created lists.
    private final class Relay: @unchecked Sendable {
        private let lock = NSLock()
        private var posts: [StoryComposePayload] = []
        var failing = false
        var lists: [StoryListAudience]? = []

        var recorded: [StoryComposePayload] {
            lock.withLock { posts }
        }

        var seams: StoryComposeSeams {
            StoryComposeSeams(
                post: { [self] payload in
                    let fail = lock.withLock { () -> Bool in
                        posts.append(payload)
                        return failing
                    }
                    if fail {
                        throw StoryPostFailure.unavailable
                    }
                },
                lists: { [self] in
                    guard let lists = lock.withLock({ lists }) else { throw StoryPostFailure.unavailable }
                    return lists
                },
                listPeople: { [StoryListPerson(id: "h1", name: "Mara Okafor")] },
                createList: { [self] name, people in
                    let created = StoryListAudience(id: "NEW-LIST", name: name, memberCount: people.count)
                    lock.withLock { lists = (lists ?? []) + [created] }
                    return created
                }
            )
        }
    }

    private static let closeFriends = StoryListAudience(id: "L1", name: "Close friends", memberCount: 2)

    func testAListedCustomListCanBeSelectedAndAnUnlistedOneCannot() async {
        let relay = Relay()
        relay.lists = [Self.closeFriends]
        let model = StoryComposerModel(seams: relay.seams)
        model.selectAudience(.list(id: "l1"))
        XCTAssertEqual(model.audience, .myStory, "nothing is listed before loadLists")

        await model.loadLists()
        XCTAssertEqual(model.lists.map(\.id), ["l1"], "ids are lowercased")
        model.selectAudience(.list(id: "other"))
        XCTAssertEqual(model.audience, .myStory)
        model.selectAudience(.list(id: "l1"))
        XCTAssertEqual(model.audience, .list(id: "l1"))
        model.selectAudience(.myStory)
        XCTAssertEqual(model.audience, .myStory, "radio: choosing My story deselects the list")
    }

    func testASelectedListThatDisappearsFallsBackToMyStory() async {
        let relay = Relay()
        relay.lists = [Self.closeFriends]
        let model = StoryComposerModel(seams: relay.seams)
        await model.loadLists()
        model.selectAudience(.list(id: "l1"))

        relay.lists = nil
        await model.loadLists()

        XCTAssertEqual(model.lists, [])
        XCTAssertEqual(model.audience, .myStory)
    }

    func testAListPostCarriesTheListAndAFailureKeepsTheSelection() async {
        let relay = Relay()
        relay.lists = [Self.closeFriends]
        relay.failing = true
        var closes = 0
        let model = StoryComposerModel(seams: relay.seams) { closes += 1 }
        await model.loadLists()
        model.selectAudience(.list(id: "l1"))
        model.updateText("Moving day")

        await model.post()

        XCTAssertEqual(relay.recorded.map(\.audience), [.list(id: "l1")])
        XCTAssertTrue(model.postFailed)
        XCTAssertEqual(model.audience, .list(id: "l1"), "a failed post keeps the selection")
        XCTAssertEqual(closes, 0)
    }

    func testNewCustomListSavesThroughTheEditorAndSelectsTheNewList() async throws {
        let model = StoryComposerModel(seams: Relay().seams)
        model.beginNewList()
        let editor = try XCTUnwrap(model.listEditor)
        model.beginNewList()
        XCTAssertTrue(model.listEditor === editor, "one editor at a time")

        await editor.load()
        editor.name = "Close friends"
        editor.toggle("h1")
        await editor.save()

        XCTAssertNil(model.listEditor)
        XCTAssertEqual(model.lists, [StoryListAudience(id: "new-list", name: "Close friends", memberCount: 1)])
        XCTAssertEqual(model.audience, .list(id: "new-list"))
    }

    func testCancellingTheEditorStoresNothingAndKeepsTheSelection() async {
        let model = StoryComposerModel(seams: Relay().seams)
        model.beginNewList()
        model.cancelNewList()
        XCTAssertNil(model.listEditor)
        XCTAssertEqual(model.audience, .myStory)
        await model.loadLists()
        XCTAssertEqual(model.lists, [])
    }
}
