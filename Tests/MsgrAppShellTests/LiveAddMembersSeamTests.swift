import Foundation
import MsgrAPI
@testable import MsgrAppShell
import MsgrChatsFeature
import MsgrConversationFeature
import MsgrCore
import MsgrProtocol
import MsgrStorage
import XCTest

/// MSGR-6.5-IOS: Add members over the REAL seam — `LiveConversationMessaging` on an encrypted store, its
/// `GroupManager` against a stub server, driven by the production `AddMembersModel` — so the roster flags, the blocked
/// filter, the handle → aci resolution, the swallowed key fan-out failure, the 403 mapping and the names the group's
/// system row is written with are pinned where the screen meets the pipeline, not on static helpers. MSGR-6.6-IOS
/// also pins locally remembered usernames reaching both candidate lists without replacing their display names.
@MainActor
final class LiveAddMembersSeamTests: XCTestCase {
    func testAContactOnlyPickIsNamedAndTheGroupRowMatchesTheDoneState() async throws {
        let seam = try Seam.make()
        defer { seam.fixture.remove() }
        seam.fixture.server.on(seam.patchRoute, .json(200, #"{"revision":2}"#))
        let model = AddMembersModel(
            conversationID: Seam.conversationID,
            groupName: "Tenants Union",
            memberCount: 2,
            groups: seam.live
        )

        await model.load()
        model.tab = .contacts
        XCTAssertEqual(model.rows.map(\.name), ["Amir Nasser"], "a contact without a 1:1 chat lost its name")
        let amir = try XCTUnwrap(model.rows.first)
        model.toggle(amir.id)
        await model.confirm()?.value

        XCTAssertNil(model.failure)
        let row = try XCTUnwrap(seam.addedRows().last, "the add wrote no system row")
        XCTAssertEqual(row, "You added Amir", "GroupManager wrote the row without the chosen contact's name")
        XCTAssertEqual(
            try AddMembersPresenter.systemRow(names: XCTUnwrap(model.added)),
            row,
            "the done state reports a different row than the group shows"
        )
        let roster = try seam.groups.info(conversationID: Seam.conversationID, localAci: seam.fixture.credential.aci)
        XCTAssertTrue(
            roster.members.contains { $0.name == "Amir Nasser" },
            "Group info lists the added contact nameless"
        )
    }

    func testRecentChatsFlagMembersAndNameTheUntitledUnknown() async throws {
        let seam = try Seam.make()
        defer { seam.fixture.remove() }

        let candidates = try await seam.live.addMemberCandidates(conversationID: Seam.conversationID)

        XCTAssertEqual(candidates.recents.map(\.name), ["Mara Okafor", "Bob Lee", "Unknown"])
        XCTAssertEqual(candidates.recents.map(\.isMember), [false, true, false], "the roster member was not flagged")
        for aci in [seam.mara, seam.bob, seam.untitled, seam.blocked] {
            XCTAssertFalse(candidates.recents.contains { $0.id == aci }, "an aci reached the screen")
        }
    }

    func testRememberedUsernamesReachRecentAndContactCandidates() async throws {
        let seam = try Seam.make()
        defer { seam.fixture.remove() }
        let peers = try seam.rememberCandidateUsernames()
        seam.contacts.found.append(DiscoveredContact(
            aci: seam.mara,
            displayName: "Mara from Contacts",
            contactName: "Mara from Contacts"
        ))
        seam.contacts.found.append(DiscoveredContact(
            aci: seam.mara.uppercased(),
            displayName: "Duplicate Mara",
            contactName: "Duplicate Mara"
        ))
        seam.contacts.found.append(DiscoveredContact(aci: seam.bob, displayName: "Bob from Contacts", contactName: nil))

        let candidates = try await seam.live.addMemberCandidates(conversationID: Seam.conversationID)
        let recent = try XCTUnwrap(candidates.recents.first { $0.name == "Mara Okafor" })
        XCTAssertEqual(recent.username, "mokafor.42")
        XCTAssertNotEqual(recent.name, recent.username)
        XCTAssertNil(candidates.recents.first { $0.name == "Bob Lee" }?.username)
        XCTAssertNil(candidates.recents.first { $0.name == "Unknown" }?.username)
        XCTAssertNil(try peers.profile(aci: seam.bob), "the no-username peer unexpectedly has a profile")

        let contacts = await seam.live.requestContactsAccess(conversationID: Seam.conversationID)
        guard case let .matched(found) = contacts else {
            return XCTFail("Contacts did not match: \(contacts)")
        }
        XCTAssertEqual(found.map(\.name), ["Amir Nasser", "Bob Lee", "Mara Okafor"])
        XCTAssertNil(found.first { $0.name == "Bob Lee" }?.username)
        let contactOnly = try XCTUnwrap(found.first { $0.name == "Amir Nasser" })
        XCTAssertEqual(contactOnly.username, "anasser.17")
        XCTAssertNotEqual(contactOnly.name, contactOnly.username)
        XCTAssertFalse(candidates.recents.contains { $0.id == contactOnly.id }, "the contact-only peer gained a chat")
        let shared = try XCTUnwrap(found.first { $0.id == recent.id }, "tabs lost their shared opaque handle")
        XCTAssertEqual(shared.name, recent.name)
        XCTAssertEqual(shared.username, recent.username)
        for aci in [seam.mara, seam.amir, seam.bob, seam.untitled, seam.blocked] {
            XCTAssertFalse((candidates.recents + found).contains { $0.id == aci }, "an aci reached the screen")
        }
    }

    func testContactsDropABlockedPeerAndThisAccount() async throws {
        let seam = try Seam.make()
        defer { seam.fixture.remove() }

        let contacts = await seam.live.requestContactsAccess(conversationID: Seam.conversationID)

        guard case let .matched(found) = contacts else {
            return XCTFail("Contacts did not match: \(contacts)")
        }
        XCTAssertEqual(found.map(\.name), ["Amir Nasser"], "a blocked peer or this account was offered")
    }

    func testAnAddResolvesHandlesToAcisInOnePatchAndSurvivesAMissedKeyFanOut() async throws {
        let seam = try Seam.make()
        defer { seam.fixture.remove() }
        seam.fixture.server.on(seam.patchRoute, .json(200, #"{"revision":2}"#))
        let candidates = try await seam.live.addMemberCandidates(conversationID: Seam.conversationID)
        let picks = candidates.recents.filter { !$0.isMember }.map(\.id)
        XCTAssertEqual(picks.count, 2)

        // The key fan-out's bundle fetch is unscripted, so it fails AFTER the PATCH committed: still a success.
        let names = try await seam.live.addMembers(picks, conversationID: Seam.conversationID)

        XCTAssertEqual(names, ["Mara Okafor", "Unknown"])
        XCTAssertEqual(try seam.addedRows(), [AddMembersPresenter.systemRow(names: names)])
        let patches = seam.fixture.server.requests(seam.patchRoute)
        XCTAssertEqual(patches.count, 1, "the add was not exactly one PATCH")
        let patch = try MsgrWire.makeDecoder().decode(GroupPatchRequest.self, from: XCTUnwrap(patches.first?.httpBody))
        XCTAssertEqual(patch.revision, 1)
        let roster = try XCTUnwrap(patch.members)
        for aci in [seam.mara, seam.untitled] {
            XCTAssertEqual(roster.first { $0.aci == aci }?.role, "member", "a picked handle did not become its aci")
        }
        XCTAssertEqual(roster.count, 4, "the PATCH roster is not the old roster plus the two picks")
        XCTAssertGreaterThan(seam.fixture.server.requests.count, 1, "the key fan-out was never attempted")
        XCTAssertEqual(
            try seam.groups.pendingKeyRecipients(groupID: Seam.groupID),
            [seam.mara, seam.untitled].sorted(),
            "the fan-out did not fail, so the swallowed `.distributionFailed` path never ran"
        )
        XCTAssertEqual(try seam.groups.group(id: Seam.groupID)?.members.count, 4, "the committed add was not stored")
    }

    func testA403IsNotAllowedAndAddsNobody() async throws {
        let seam = try Seam.make()
        defer { seam.fixture.remove() }
        seam.fixture.server.on(seam.patchRoute, .json(403, #"{"error":"FORBIDDEN"}"#))
        let candidates = try await seam.live.addMemberCandidates(conversationID: Seam.conversationID)
        let mara = try XCTUnwrap(candidates.recents.first { $0.name == "Mara Okafor" })

        do {
            _ = try await seam.live.addMembers([mara.id], conversationID: Seam.conversationID)
            XCTFail("a 403 was reported as a success")
        } catch {
            XCTAssertEqual(error as? GroupActionError, .notAllowed)
        }
        XCTAssertEqual(try seam.groups.group(id: Seam.groupID)?.members.count, 2)
        XCTAssertEqual(try seam.addedRows(), [])
    }

    func testAFailedContactsLookupIsNotAnEmptyContactList() async throws {
        let seam = try Seam.make()
        defer { seam.fixture.remove() }
        seam.contacts.fail(with: .failed)

        let contacts = await seam.live.requestContactsAccess(conversationID: Seam.conversationID)

        XCTAssertNotEqual(contacts, .matched([]), "an offline lookup read as \"no contacts use msgr\"")
        XCTAssertNotEqual(contacts, .limitedNoMatches)
        XCTAssertEqual(contacts, .unavailable)
    }

    func testARateLimitedLookupIsNotAConnectionError() async throws {
        let seam = try Seam.make()
        defer { seam.fixture.remove() }
        seam.contacts.fail(with: .rateLimited)

        let contacts = await seam.live.requestContactsAccess(conversationID: Seam.conversationID)

        XCTAssertNotEqual(contacts, .unavailable, "the daily lookup budget read as \"check your connection\"")
        XCTAssertEqual(contacts, .rateLimited)
    }

    func testOpeningWithContactsGrantedLooksUpInsteadOfListingNamelessMatches() async throws {
        let seam = try Seam.make()
        defer { seam.fixture.remove() }

        let candidates = try await seam.live.addMemberCandidates(conversationID: Seam.conversationID)

        XCTAssertEqual(candidates.contacts, .searching, "the stored matches (hashes and acis, no names) were listed")
    }
}

private typealias Seam = AddMembersSeamFixture

/// A registered account's real store with a group (this account and Bob), four 1:1 chats — Mara and Bob titled, one
/// untitled, one blocked — and a Contacts permission that matches Amir (no 1:1 chat), the blocked peer and this
/// account.
@MainActor
struct AddMembersSeamFixture {
    static let groupID = "6a1f2b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b"
    static let conversationID = "add-members-live-group"

    let fixture: ShellFixture
    let live: LiveConversationMessaging
    let contacts: ScriptedContactDiscovery
    let groups: GroupStore
    let mara = UUID().uuidString.lowercased()
    let bob = UUID().uuidString.lowercased()
    let untitled = UUID().uuidString.lowercased()
    let blocked = UUID().uuidString.lowercased()
    let amir = UUID().uuidString.lowercased()

    var patchRoute: String {
        "PATCH /v1/groups/\(Self.groupID)"
    }

    static func make(
        fixture existingFixture: ShellFixture? = nil,
        discovery: (any ContactDiscovering)? = nil
    ) throws -> AddMembersSeamFixture {
        let fixture = try existingFixture ?? ShellFixture()
        let contacts = ScriptedContactDiscovery()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RouteStubURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let live = LiveConversationMessaging(
            database: fixture.launch,
            keychain: fixture.keychain,
            baseURL: fixture.server.client.baseURL,
            credential: fixture.credential,
            preferences: { .defaults },
            linkMetadata: LinkPreviewFetcher(),
            sounds: { nil },
            donations: nil,
            transport: URLSessionAttachmentTransport(session: session),
            attachmentStore: EncryptedAttachmentStore(root: fixture.directory.appendingPathComponent("attachments")),
            downloadClaims: AttachmentDownloadClaims(now: { Date(timeIntervalSince1970: 1) }),
            session: session,
            contactDiscovery: discovery ?? contacts
        )
        let seam = AddMembersSeamFixture(
            fixture: fixture,
            live: live,
            contacts: contacts,
            groups: GroupStore(database: fixture.database)
        )
        try seam.seed()
        return seam
    }

    /// The group conversation's "You added …" rows, oldest first.
    func addedRows() throws -> [String] {
        try MessageStore(database: fixture.database).snapshot(conversationID: Self.conversationID).messages
            .filter { $0.kind == .system }
            .compactMap(\.body)
            .filter { $0.hasPrefix("You added") }
    }

    func rememberCandidateUsernames() throws -> PeerProfileStore {
        let peers = PeerProfileStore(database: fixture.database)
        try peers.rememberUsername(aci: mara, username: XCTUnwrap(Username("mokafor.42")))
        try peers.rememberUsername(aci: amir, username: XCTUnwrap(Username("anasser.17")))
        // Remembering a username also retitles a direct chat. A fetched profile name keeps the recent peer's
        // display name distinct, so copying the title into `username` cannot satisfy this regression.
        let key = Data(repeating: 9, count: PeerProfileStore.keyLength)
        try peers.learnProfileKey(aci: mara, key: key)
        try peers.learnProfileKey(aci: amir, key: key)
        XCTAssertTrue(try peers.recordFetch(
            aci: mara,
            key: key,
            profile: FetchedProfile(
                name: XCTUnwrap(ProfileName("Mara Okafor")),
                about: nil,
                avatar: Data(repeating: 7, count: 64 * 1024)
            ),
            now: 5000
        ))
        XCTAssertTrue(try peers.recordFetch(
            aci: amir,
            key: key,
            profile: FetchedProfile(name: nil, about: nil, avatar: Data(repeating: 8, count: 64 * 1024)),
            now: 5000
        ))
        return peers
    }

    private func seed() throws {
        try groups.save(
            GroupRecord(
                id: Self.groupID,
                key: Data(repeating: 7, count: 32),
                revision: 1,
                name: "Tenants Union",
                description: "",
                timerSeconds: 0,
                permissions: GroupPermissions(
                    addMembers: .members,
                    sendMessages: .members,
                    editInfo: .admins,
                    pinMessages: .admins
                ),
                inviteLinkApproval: false,
                members: [GroupMember(aci: fixture.credential.aci, role: .admin), GroupMember(aci: bob, role: .member)],
                senderKeyDistributed: true
            ),
            conversationID: Self.conversationID
        )
        let conversations = ConversationStore(database: fixture.database)
        try chat(conversations, aci: blocked, title: "Zed Blocked", at: 4000)
        try conversations.setBlocked(true, conversationID: "direct-\(blocked)")
        try chat(conversations, aci: mara, title: "Mara Okafor", at: 3000)
        try chat(conversations, aci: bob, title: "Bob Lee", at: 2000)
        try chat(conversations, aci: untitled, title: nil, at: 1000)
        try DiscoveredContactStore(database: fixture.database).replaceMatches(
            [
                DiscoveredMatch(numberHash: "hash-amir", aci: amir),
                DiscoveredMatch(numberHash: "hash-zed", aci: blocked),
            ],
            now: 1
        )
        contacts.found = [
            DiscoveredContact(aci: amir, displayName: "Amir Nasser", contactName: "Amir Nasser"),
            DiscoveredContact(aci: blocked, displayName: "Zed Blocked", contactName: "Zed Blocked"),
            DiscoveredContact(aci: fixture.credential.aci, displayName: "Me", contactName: "Me"),
        ]
    }

    /// An accepted 1:1 chat with one message at `at` (ms-epoch); untitled when `title` is nil.
    private func chat(_ conversations: ConversationStore, aci: String, title: String?, at: Int64) throws {
        let id: String
        if let title {
            id = "direct-\(aci)"
            try conversations.insertConversation(
                NewConversation(id: id, kind: .direct, title: title, recipientAci: aci)
            )
        } else {
            id = try conversations.openOrCreateDirectConversation(aci: aci)
        }
        try conversations.insertMessage(NewMessage(id: "\(id)-last", conversationID: id, timestamp: at, body: "Hi"))
    }
}

/// Contacts already authorized, discovering `found` (or failing with the scripted failure).
final class ScriptedContactDiscovery: ContactDiscovering, @unchecked Sendable {
    private let lock = NSLock()
    private var matches: [DiscoveredContact] = []
    private var requests = 0
    var lookupCount: Int {
        lock.withLock { requests }
    }

    private var failure: ContactDiscoveryFailure?

    var found: [DiscoveredContact] {
        get { lock.withLock { matches } }
        set { lock.withLock { matches = newValue } }
    }

    func fail(with failure: ContactDiscoveryFailure) {
        lock.withLock { self.failure = failure }
    }

    func access() async -> ContactsAccess {
        .authorized
    }

    func requestAccess() async -> ContactsAccess {
        .authorized
    }

    func discover() async throws(ContactDiscoveryFailure) -> [DiscoveredContact] {
        let (found, failure) = lock.withLock {
            requests += 1
            return (matches, self.failure)
        }
        if let failure {
            throw failure
        }
        return found
    }
}
