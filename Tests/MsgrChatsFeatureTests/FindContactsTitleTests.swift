import Foundation
import MsgrChatsFeature
import MsgrCore
import MsgrSecurity
import MsgrStorage
import XCTest

/// MSGR-2.12-IOS: a user added from device contacts is named by ONE fallback chain — their decrypted profile name, else
/// their username, else the device contact's name — and never reads "Unknown" while any of those exists. Driven through
/// the production path (`ChatListModel.makeFindContacts()` → `FindContactsModel.choose` → the store) over a real
/// encrypted database on a temp path; the assertions read the rendered chat-list row and the stored title.
@MainActor
final class FindContactsTitleTests: XCTestCase {
    private static let aci = "8c4a2e6b-1f3d-4a5b-9c7d-0e1f2a3b4c5d"
    private static let mara = DiscoveredContact(aci: aci, displayName: "Mara Boone", contactName: "Mara Boone")

    private var directory: URL?
    private var database: MsgrDatabase?
    private var store: ConversationStore?
    private var started: ChatListModel?

    override func setUp() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FindContactsTitleTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        let database = try MsgrDatabase.open(
            at: directory.appendingPathComponent(MsgrDatabase.fileName),
            keychain: InMemoryKeychain()
        )
        self.database = database
        store = ConversationStore(database: database)
    }

    override func tearDown() async throws {
        started?.stop()
        started = nil
        store = nil
        database = nil
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func startedModel(found: [DiscoveredContact]) async throws -> (ChatListModel, FindContactsModel) {
        let store = try XCTUnwrap(store)
        let model = ChatListModel(
            makeStore: { store },
            contactDiscovery: FakeContactDiscovery(.authorized, found: found)
        )
        started = model
        model.start()
        await waitUntil("the list loads") { model.phase == .ready }
        let find = try XCTUnwrap(model.makeFindContacts())
        await find.start()
        XCTAssertEqual(find.phase, .results(found))
        return (model, find)
    }

    /// The stored `conversations.title`, read through the chat list's own snapshot.
    private func storedTitle(_ id: String) throws -> String? {
        try XCTUnwrap(store).snapshot(ChatListQuery()).entries.first { $0.id == id }?.title
    }

    private func learnKey(_ profiles: PeerProfileStore) throws -> Data {
        let key = Data(repeating: 0x42, count: PeerProfileStore.keyLength)
        try profiles.learnProfileKey(aci: Self.aci, key: key)
        return key
    }

    /// The ticket's repro: no profile name, no username — the row and the stored title read the contact's name, not
    /// "Unknown". Red before MSGR-2.12-IOS (the chosen contact's name was dropped at `choose`; the row read "Unknown").
    func testAContactWithNoProfileOrUsernameIsNamedByTheDeviceContactName() async throws {
        let (model, find) = try await startedModel(found: [Self.mara])

        let id = try XCTUnwrap(find.choose(Self.mara), "choosing the contact opened no conversation")

        await waitUntil("the row reads the contact name") {
            model.rows.contains { $0.id == id && $0.name == "Mara Boone" }
        }
        XCTAssertEqual(try storedTitle(id), "Mara Boone")
        XCTAssertFalse(model.rows.contains { $0.name == "Unknown" }, "a named contact still read Unknown")
        XCTAssertFalse(model.rows.contains { $0.name == Self.aci }, "an aci was shown")
    }

    /// A later profile fetch that yields no name never clears the contact-name fallback.
    func testANamelessProfileFetchKeepsTheContactName() async throws {
        let (model, find) = try await startedModel(found: [Self.mara])
        let id = try XCTUnwrap(find.choose(Self.mara))
        let profiles = try PeerProfileStore(database: XCTUnwrap(database))
        let key = try learnKey(profiles)

        XCTAssertTrue(try profiles.recordFetch(
            aci: Self.aci,
            key: key,
            profile: FetchedProfile(name: nil, about: nil, avatar: nil),
            now: 1
        ))

        XCTAssertEqual(try storedTitle(id), "Mara Boone")
        await waitUntil("the row reads the contact name") {
            model.rows.contains { $0.id == id && $0.name == "Mara Boone" }
        }
    }

    /// The profile name, once decrypted, wins over the contact name (and the row follows live).
    func testAProfileNameRetitlesOverTheContactName() async throws {
        let (model, find) = try await startedModel(found: [Self.mara])
        let id = try XCTUnwrap(find.choose(Self.mara))
        let profiles = try PeerProfileStore(database: XCTUnwrap(database))
        let key = try learnKey(profiles)

        try profiles.recordFetch(
            aci: Self.aci,
            key: key,
            profile: FetchedProfile(name: ProfileName("Mara Real"), about: nil, avatar: nil),
            now: 1
        )

        await waitUntil("the row reads the profile name") {
            model.rows.contains { $0.id == id && $0.name == "Mara Real" }
        }
        XCTAssertEqual(try storedTitle(id), "Mara Real")
    }

    /// A contact the address book has no name for shows "Contact on msgr" in the picker only: the placeholder is never
    /// stored as a name. With no name source at all the row correctly reads "Unknown".
    func testThePickerPlaceholderIsNeverStoredAsAName() async throws {
        let nameless = DiscoveredContact(aci: Self.aci, displayName: "Contact on msgr", contactName: nil)
        let (model, find) = try await startedModel(found: [nameless])

        let id = try XCTUnwrap(find.choose(nameless))

        await waitUntil("the row is listed") { model.rows.contains { $0.id == id } }
        XCTAssertNil(try storedTitle(id), "the placeholder was stored")
        XCTAssertEqual(model.rows.first { $0.id == id }?.name, "Unknown")
        let profile = try PeerProfileStore(database: XCTUnwrap(database)).profile(aci: Self.aci)
        XCTAssertNil(profile?.contactName)
    }
}
