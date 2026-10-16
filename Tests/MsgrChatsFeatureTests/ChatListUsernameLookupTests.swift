import Foundation
import MsgrChatsFeature
import MsgrCore
import MsgrSecurity
import MsgrStorage
import XCTest

/// MSGR-4.9-IOS: New message's username lookup through `ChatListModel.openConversation(username:)`, over a real
/// encrypted database on a temp path and a `FakeUsernameResolver` (this module never links MsgrAPI). A name is
/// canonicalised before it is looked up, a malformed one never reaches the resolver, and a found aci opens (creating
/// when needed) its direct conversation.
@MainActor
final class ChatListUsernameLookupTests: XCTestCase {
    private var directory: URL?
    private var store: ConversationStore?
    private var started: ChatListModel?

    override func setUp() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChatListUsernameLookupTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        let database = try MsgrDatabase.open(
            at: directory.appendingPathComponent(MsgrDatabase.fileName),
            keychain: InMemoryKeychain()
        )
        store = ConversationStore(database: database)
    }

    override func tearDown() async throws {
        started?.stop()
        started = nil
        store = nil
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func lookupModel(_ resolver: FakeUsernameResolver) throws -> ChatListModel {
        let store = try XCTUnwrap(store)
        return ChatListModel(makeStore: { store }, usernameResolver: resolver)
    }

    func testAFoundUsernameIsLookedUpCanonicallyAndOpensTheConversationForItsAci() async throws {
        let aci = "8c4a2e6b-1f3d-4a5b-9c7d-0e1f2a3b4c5d"
        let resolver = FakeUsernameResolver(.found(aci: aci))
        let model = try lookupModel(resolver)
        started = model
        XCTAssertTrue(model.canLookUpUsernames)
        model.start()
        await waitUntil("the list loads") { model.phase == .ready }

        let outcome = await model.openConversation(username: " Rowan.42 ")

        XCTAssertEqual(resolver.lookups, try [XCTUnwrap(Username("rowan.42"))])
        guard case let .opened(id) = outcome else { return XCTFail("the lookup did not open a conversation") }
        await waitUntil("the conversation is listed") { model.rows.contains { $0.id == id } }
        XCTAssertEqual(try model.openDirectConversation(aci: aci), id, "it is the direct conversation for the aci")
        let again = await model.openConversation(username: "rowan.42")
        XCTAssertEqual(again, .opened(conversationID: id), "a second lookup reopens the same conversation")
    }

    func testAnUnknownUsernameIsNotFound() async throws {
        let resolver = FakeUsernameResolver(.notFound)
        let model = try lookupModel(resolver)

        let outcome = await model.openConversation(username: "nobody.11")

        XCTAssertEqual(outcome, .notFound)
        XCTAssertEqual(outcome.message, "No one has that username")
        XCTAssertEqual(resolver.lookups.count, 1)
    }

    func testTextThatCannotBeAUsernameIsNotFoundWithoutALookup() async throws {
        let resolver = FakeUsernameResolver(.found(aci: "8c4a2e6b-1f3d-4a5b-9c7d-0e1f2a3b4c5d"))
        let model = try lookupModel(resolver)

        for typed in ["rowan", "ab.42", "rowan.4", "+15550101234"] {
            let outcome = await model.openConversation(username: typed)
            XCTAssertEqual(outcome, .notFound, typed)
        }
        XCTAssertTrue(resolver.lookups.isEmpty, "a malformed name reached the resolver")
    }

    func testAFailedLookupIsFailed() async throws {
        let model = try lookupModel(FakeUsernameResolver(.failed))

        let outcome = await model.openConversation(username: "rowan.42")

        XCTAssertEqual(outcome, .failed)
        XCTAssertEqual(outcome.message, "Could not look that up. Try again.")
    }

    func testAResolvedAciThatIsNotAUUIDIsFailed() async throws {
        let model = try lookupModel(FakeUsernameResolver(.found(aci: "+15550101234")))

        let outcome = await model.openConversation(username: "rowan.42")

        XCTAssertEqual(outcome, .failed)
    }

    func testWithoutAResolverNoLookupIsOffered() async throws {
        let store = try XCTUnwrap(store)
        let model = ChatListModel(makeStore: { store })

        XCTAssertFalse(model.canLookUpUsernames)
        let outcome = await model.openConversation(username: "rowan.42")
        XCTAssertEqual(outcome, .failed)
    }

    // MARK: - MSGR-2.9-IOS: the username is the fallback name

    func testTheLookedUpUsernameTitlesTheRowInsteadOfUnknownAndNoDuplicateAppears() async throws {
        let aci = "8c4a2e6b-1f3d-4a5b-9c7d-0e1f2a3b4c5d"
        let store = try XCTUnwrap(store)
        // A build-8 conversation with this peer already exists, untitled ("Unknown").
        let existing = try store.openOrCreateDirectConversation(aci: aci)
        let model = try lookupModel(FakeUsernameResolver(.found(aci: aci)))
        started = model
        model.start()
        await waitUntil("the untitled row loads") { model.rows.contains { $0.id == existing && $0.name == "Unknown" } }

        let outcome = await model.openConversation(username: "Rowan.42")

        XCTAssertEqual(outcome, .opened(conversationID: existing), "the existing conversation is reused")
        await waitUntil("the row reads the username") {
            model.rows.contains { $0.id == existing && $0.name == "rowan.42" }
        }
        XCTAssertEqual(model.rows.filter { $0.name == "rowan.42" }.count, 1)
        XCTAssertFalse(model.rows.contains { $0.name == aci }, "an aci was shown")
    }

    func testFindContactsIsOfferedOnlyWithDiscoveryAndBuildingItNeverAsksForContacts() async throws {
        let store = try XCTUnwrap(store)
        let without = ChatListModel(makeStore: { store })
        XCTAssertFalse(without.canFindContacts)
        XCTAssertNil(without.makeFindContacts())

        let discovery = FakeContactDiscovery(.notDetermined)
        let model = ChatListModel(makeStore: { store }, contactDiscovery: discovery)
        XCTAssertTrue(model.canFindContacts)
        let find = try XCTUnwrap(model.makeFindContacts())
        await find.start()
        XCTAssertEqual(discovery.requests, 0, "opening Find contacts prompted for Contacts")
        XCTAssertEqual(find.phase, .needsPermission)
    }
}
