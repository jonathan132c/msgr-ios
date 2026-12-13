@testable import MsgrChatsFeature
import MsgrDesign
import MsgrStorage
import XCTest

/// MSGR-32.6-IOS: `NewMessageSearch`, the iPad New message sheet's one model and copy owner — the artboard's filter,
/// its Contacts / Results label, the action rows' gate and the ticket's verbatim empty-state sentence.
final class NewMessageSearchTests: XCTestCase {
    private static func contact(_ id: String, _ title: String, _ username: String?) -> NewMessageContact {
        NewMessageContact(record: NewMessageContactRecord(id: id, title: title, username: username))
    }

    private static let all = [
        contact("dad", "Dad", nil),
        contact("jonas-reyes", "Jonas Reyes", "jonas.88"),
        contact("mara-okafor", "Mara Okafor", "mara.21"),
        contact("priya-lal", "Priya Lal", nil),
        contact("tomas", "Tomás Vidal", "tomas.vidal.15"),
    ]

    private var contacts: [NewMessageContact] {
        Self.all
    }

    /// AC2: "zz" matches nobody, and the empty state is the ticket's sentence, character for character.
    func testZzShowsTheEmptyStateVerbatim() {
        let search = NewMessageSearch(contacts: contacts, query: "zz")
        XCTAssertEqual(
            search.emptyText,
            "No contacts match. Search by exact username to reach someone new; they'll get a message request."
        )
        XCTAssertTrue(search.contacts.isEmpty)
        XCTAssertEqual(search.sectionTitle, "Results")
        XCTAssertFalse(search.showsActions)
    }

    func testNoQueryListsEveryContactUnderContactsWithTheActionRows() {
        for query in ["", "   ", "\n"] {
            let search = NewMessageSearch(contacts: contacts, query: query)
            XCTAssertEqual(search.contacts, contacts, "query \(query.debugDescription)")
            XCTAssertEqual(search.sectionTitle, "Contacts")
            XCTAssertTrue(search.showsActions)
            XCTAssertTrue(search.isQueryEmpty)
            XCTAssertNil(search.emptyText)
        }
    }

    func testAQueryFiltersByNameAndLabelsTheListResults() {
        let search = NewMessageSearch(contacts: contacts, query: "mar")
        XCTAssertEqual(search.contacts.map(\.name), ["Mara Okafor"])
        XCTAssertEqual(search.sectionTitle, "Results")
        XCTAssertFalse(search.showsActions)
        XCTAssertNil(search.emptyText)
    }

    func testAQueryMatchesAUsernameWithoutItsAtSign() {
        XCTAssertEqual(NewMessageSearch(contacts: contacts, query: "jonas.88").contacts.map(\.id), ["jonas-reyes"])
        XCTAssertEqual(NewMessageSearch(contacts: contacts, query: "priya.lal").contacts.map(\.id), [])
        XCTAssertEqual(NewMessageSearch(contacts: contacts, query: "@").contacts.map(\.id), [], "the @ is not matched")
    }

    func testMatchingIgnoresCaseDiacriticsAndSurroundingSpace() {
        XCTAssertEqual(NewMessageSearch(contacts: contacts, query: "  MARA ").contacts.map(\.id), ["mara-okafor"])
        XCTAssertEqual(NewMessageSearch(contacts: contacts, query: "tomas").contacts.map(\.id), ["tomas"])
        XCTAssertEqual(NewMessageSearch(contacts: contacts, query: "TOMÁS").contacts.map(\.id), ["tomas"])
    }

    func testNoContactsAndNoQueryShowsTheEmptyStateUnderContacts() {
        let search = NewMessageSearch(contacts: [], query: "")
        XCTAssertEqual(search.emptyText, NewMessageSearch.noMatch)
        XCTAssertEqual(search.sectionTitle, "Contacts")
        XCTAssertTrue(search.showsActions)
    }

    func testTheLookupNameIsTheTrimmedQueryWithoutALeadingAt() {
        XCTAssertEqual(NewMessageSearch(contacts: contacts, query: " @zz.01 ").lookupName, "zz.01")
        XCTAssertEqual(NewMessageSearch(contacts: contacts, query: "zz.01").lookupName, "zz.01")
        XCTAssertNil(NewMessageSearch(contacts: contacts, query: "  ").lookupName)
        XCTAssertNil(NewMessageSearch(contacts: contacts, query: "@").lookupName)
    }

    func testAContactIsBuiltLikeAChatRow() {
        let unnamed = NewMessageContact(record: NewMessageContactRecord(id: "x", title: "  ", username: " "))
        XCTAssertEqual(unnamed.name, "Unknown")
        XCTAssertNil(unnamed.handle)
        let mara = contacts[2]
        XCTAssertEqual(mara.initials, "MO")
        XCTAssertEqual(mara.handle, "@mara.21")
        XCTAssertEqual(
            mara.tintIndex, ChatRowPresenter.tintIndex(for: "mara-okafor", count: MsgrColor.avatarTints.count)
        )
    }

    func testTheCopyIsTheArtboards() {
        XCTAssertEqual(NewMessageSearch.title, "New message")
        XCTAssertEqual(NewMessageSearch.searchPlaceholder, "Name, username or number")
        XCTAssertEqual(NewMessageSearch.newGroup, "New group")
        XCTAssertEqual(NewMessageSearch.findByUsername, "Find by username")
        XCTAssertEqual(NewMessageSearch.findByPhone, "Find by phone number")
    }
}
