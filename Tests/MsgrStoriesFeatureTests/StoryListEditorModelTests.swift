import MsgrStorage
@testable import MsgrStoriesFeature
import XCTest

/// MSGR-23.16-IOS: the New custom list editor's rules off the simulator — Save needs a name and a pick, the picks go
/// out in the offered order with the trimmed name, a failure keeps everything, and only a success reaches `onSaved`.
@MainActor
final class StoryListEditorModelTests: XCTestCase {
    private nonisolated static let people = [
        StoryListPerson(id: "h-jonas", name: "Jonas Reyes"), StoryListPerson(id: "h-mara", name: "Mara Okafor"),
    ]

    /// Records every createList; fails while `failing` is set.
    private final class Store: @unchecked Sendable {
        private let lock = NSLock()
        private var calls: [(String, [String])] = []
        var failing = false

        var created: [(String, [String])] {
            lock.withLock { calls }
        }

        var seams: StoryComposeSeams {
            StoryComposeSeams(
                post: { _ in },
                listPeople: { StoryListEditorModelTests.people },
                createList: { [self] name, people in
                    let fail = lock.withLock { () -> Bool in
                        calls.append((name, people))
                        return failing
                    }
                    if fail {
                        throw StoryPostFailure.unavailable
                    }
                    return StoryListAudience(id: "l1", name: name, memberCount: people.count)
                }
            )
        }
    }

    private var saved: [StoryListAudience] = []

    private func editor(_ store: Store) -> StoryListEditorModel {
        StoryListEditorModel(seams: store.seams) { [weak self] list in self?.saved.append(list) }
    }

    func testItOffersThePeopleAndSaveNeedsANameAndAPick() async {
        let editor = editor(Store())
        XCTAssertTrue(editor.isLoading)
        await editor.load()
        XCTAssertFalse(editor.isLoading)
        XCTAssertEqual(editor.people, Self.people)
        XCTAssertFalse(editor.canSave)

        editor.name = "   "
        editor.toggle("h-mara")
        XCTAssertFalse(editor.canSave, "a blank name")
        editor.name = "Close friends"
        XCTAssertTrue(editor.canSave)
        editor.toggle("h-mara")
        XCTAssertFalse(editor.canSave, "no one picked")
    }

    func testAnUnknownHandleCannotBePicked() async {
        let editor = editor(Store())
        await editor.load()
        editor.toggle("h-nobody")
        XCTAssertEqual(editor.selected, [])
    }

    func testSaveSendsTheTrimmedNameAndThePicksInOfferedOrder() async {
        let store = Store()
        let editor = editor(store)
        await editor.load()
        editor.name = "  Close friends "
        editor.toggle("h-mara")
        editor.toggle("h-jonas")

        await editor.save()

        XCTAssertEqual(store.created.map(\.0), ["Close friends"])
        XCTAssertEqual(store.created.map(\.1), [["h-jonas", "h-mara"]])
        XCTAssertEqual(saved, [StoryListAudience(id: "l1", name: "Close friends", memberCount: 2)])
        XCTAssertFalse(editor.saveFailed)
    }

    func testAFailedSaveKeepsTheNameAndPicksAndReachesNoOne() async {
        let store = Store()
        store.failing = true
        let editor = editor(store)
        await editor.load()
        editor.name = "Close friends"
        editor.toggle("h-mara")

        await editor.save()

        XCTAssertTrue(editor.saveFailed)
        XCTAssertEqual(editor.name, "Close friends")
        XCTAssertEqual(editor.selected, ["h-mara"])
        XCTAssertEqual(saved, [])
        XCTAssertTrue(editor.canSave, "it can be saved again")
    }

    /// MSGR-11.176-IOS: the people read fails while `failing` is set, so a failure and an empty answer differ.
    private final class People: @unchecked Sendable {
        private let lock = NSLock()
        private var fail = false
        private var answer = StoryListEditorModelTests.people

        var failing: Bool {
            get { lock.withLock { fail } }
            set { lock.withLock { fail = newValue } }
        }

        var offered: [StoryListPerson] {
            get { lock.withLock { answer } }
            set { lock.withLock { answer = newValue } }
        }

        var seams: StoryComposeSeams {
            StoryComposeSeams(post: { _ in }, listPeople: { [self] in
                if failing {
                    throw StoryPostFailure.unavailable
                }
                return offered
            })
        }
    }

    func testAFailedPeopleReadIsAFailureNotAnEmptyList() async {
        let people = People()
        people.failing = true
        let editor = StoryListEditorModel(seams: people.seams) { _ in }

        await editor.load()

        XCTAssertTrue(editor.peopleFailed, "a failed read is told apart from having no one")
        XCTAssertFalse(editor.isLoading)
        XCTAssertEqual(editor.people, [])
    }

    func testAFailedReloadKeepsThePeopleAndThePicks() async {
        let people = People()
        let editor = StoryListEditorModel(seams: people.seams) { _ in }
        await editor.load()
        editor.toggle("h-mara")

        people.failing = true
        await editor.load()

        XCTAssertTrue(editor.peopleFailed)
        XCTAssertEqual(editor.people, Self.people, "a failed read never wipes the people already offered")
        XCTAssertEqual(editor.selected, ["h-mara"], "nor the picks")
    }

    func testRetryAfterRecoveryOffersThePeopleAndClearsTheFailure() async {
        let people = People()
        let editor = StoryListEditorModel(seams: people.seams) { _ in }
        await editor.load()
        editor.toggle("h-mara")
        editor.toggle("h-jonas")
        people.failing = true
        await editor.load()

        people.failing = false
        people.offered = [StoryListPerson(id: "h-mara", name: "Mara Okafor")]
        await editor.load()

        XCTAssertFalse(editor.peopleFailed)
        XCTAssertEqual(editor.people.map(\.id), ["h-mara"])
        XCTAssertEqual(editor.selected, ["h-mara"], "a successful read still drops picks no longer offered")
    }

    func testAnEmptyPeopleReadIsNotAFailure() async {
        let people = People()
        people.offered = []
        let editor = StoryListEditorModel(seams: people.seams) { _ in }

        await editor.load()

        XCTAssertFalse(editor.peopleFailed)
        XCTAssertEqual(editor.people, [])
        XCTAssertFalse(editor.isLoading)
    }

    func testANotReadySaveSendsNothing() async {
        let store = Store()
        let editor = editor(store)
        await editor.load()
        await editor.save()
        XCTAssertTrue(store.created.isEmpty)
    }
}
