import Foundation
import MsgrAPI
@testable import MsgrAppShell
@testable import MsgrChatsFeature
@testable import MsgrConversationFeature
import MsgrCore
import MsgrStorage
import SwiftUI
import XCTest

/// MSGR-2.9-IOS AC5: Find contacts' live seam reads only what the source permits, normalises numbers to E.164 with the
/// device region, sends only hashes (never a number or a name), stores only hashes and acis, and never prompts unless
/// asked while undetermined.
final class LiveContactDiscoveryTests: XCTestCase {
    private final class ScriptedSource: ContactNumberSource, @unchecked Sendable {
        private let lock = NSLock()
        private var current: ContactsAccess
        private let readable: [AddressBookContact]
        private var prompts = 0
        private var reads = 0

        init(_ access: ContactsAccess, _ readable: [AddressBookContact]) {
            current = access
            self.readable = readable
        }

        var requestCount: Int {
            lock.withLock { prompts }
        }

        var readCount: Int {
            lock.withLock { reads }
        }

        func access() -> ContactsAccess {
            lock.withLock { current }
        }

        func requestAccess() async -> ContactsAccess {
            lock.withLock {
                prompts += 1
                current = .authorized
                return current
            }
        }

        func contacts() throws -> [AddressBookContact] {
            lock.withLock {
                reads += 1
                return readable
            }
        }
    }

    private static let pepper = Data("test-pepper".utf8)
    private static let maraAci = "8c4a2e6b-1f3d-4a5b-9c7d-0e1f2a3b4c5d"
    private static let keylessName = "Mara, initials, safety number verified"

    private var fixture: ShellFixture?

    override func tearDown() async throws {
        fixture?.remove()
        fixture = nil
    }

    private func discovery(_ source: ScriptedSource, _ fixture: ShellFixture) -> LiveContactDiscovery {
        let database = fixture.database
        return LiveContactDiscovery(
            source: source,
            manager: DiscoveryManager(client: fixture.server.client, sleep: { _ in }),
            database: { database },
            keychain: fixture.keychain,
            region: CallingCode.forRegion("GB") ?? .unitedStates,
            now: { Date(timeIntervalSince1970: 5) }
        )
    }

    func testOnlyHashesLeaveAndTheMatchKeepsItsAddressBookNameInMemory() async throws {
        let fixture = try ShellFixture()
        self.fixture = fixture
        let mara = try XCTUnwrap(E164("+442079460958"))
        let maraHash = DiscoveryManager.numberHash(mara, pepper: Self.pepper)
        fixture.server.on("GET /v1/discovery/pepper", .json(200, #"{"pepper":"dGVzdC1wZXBwZXI="}"#))
        fixture.server.on(
            "POST /v1/discovery/numbers",
            .json(200, #"{"matches":[{"numberHash":"\#(maraHash)","aci":"\#(Self.maraAci)"}]}"#)
        )
        let source = ScriptedSource(.authorized, [
            AddressBookContact(displayName: "Mara Okafor", numbers: ["020 7946 0958", "+44 20 7946 0958"]),
            AddressBookContact(displayName: "Joe", numbers: ["07700 900123", "not a number"]),
        ])

        let found = try await discovery(source, fixture).discover()

        XCTAssertEqual(
            found,
            [DiscoveredContact(aci: Self.maraAci, displayName: "Mara Okafor", contactName: "Mara Okafor")]
        )
        let post = try XCTUnwrap(fixture.server.requests("POST /v1/discovery/numbers").first?.httpBody)
        let body = try XCTUnwrap(String(data: post, encoding: .utf8))
        XCTAssertFalse(body.contains("Mara") || body.contains("Joe"), "a contact name left the device")
        XCTAssertFalse(body.contains("7946") || body.contains("+44"), "a raw number left the device")
        let hashes = try XCTUnwrap(JSONSerialization.jsonObject(with: post) as? [String: [String]])["hashes"]
        XCTAssertEqual(hashes?.count, 2, "the national and international spellings of one number are one hash")
        XCTAssertEqual(
            try DiscoveredContactStore(database: fixture.database).matches(),
            [DiscoveredMatch(numberHash: maraHash, aci: Self.maraAci)]
        )
    }

    private func matchedContacts(_ fixture: ShellFixture) throws -> ScriptedSource {
        let source = ScriptedSource(.authorized, [
            AddressBookContact(displayName: "Mara", numbers: ["020 7946 0958"]),
            AddressBookContact(displayName: Self.keylessName, numbers: ["07700 900123"]),
        ])
        let number = try XCTUnwrap(E164("+442079460958"))
        let hash = DiscoveryManager.numberHash(number, pepper: Self.pepper)
        let joe = try XCTUnwrap(E164("+447700900123"))
        let joeHash = DiscoveryManager.numberHash(joe, pepper: Self.pepper)
        let joeAci = "1a2b3c4d-5e6f-4a7b-8c9d-0e1f2a3b4c5d"
        fixture.server.on("GET /v1/discovery/pepper", .json(200, #"{"pepper":"dGVzdC1wZXBwZXI="}"#))
        fixture.server.on(
            "POST /v1/discovery/numbers",
            .json(
                200,
                #"{"matches":[{"numberHash":"\#(hash)","aci":"\#(Self.maraAci)"}, "#
                    + #"{"numberHash":"\#(joeHash)","aci":"\#(joeAci)"}]}"#
            )
        )
        return source
    }

    @MainActor
    func testBothPickersShowVerifiedAvatarsAndLabelsWithoutAnExistingChat() async throws {
        let fixture = try ShellFixture()
        defer { fixture.remove() }
        let source = try matchedContacts(fixture)
        try fixture.seedBadgeIdentity(aci: Self.maraAci)
        try fixture.setBadgeVerified(true, aci: Self.maraAci)
        let live = discovery(source, fixture)
        let seam = try AddMembersSeamFixture.make(fixture: fixture, discovery: live)
        let chats = ConversationStore(database: fixture.database)
        let before = try chats.snapshot(ChatListQuery()).entries
        let model = FindContactsModel(discovering: live, openSettings: {}, open: { _, _ in nil })
        let mara = DiscoveredContact(aci: Self.maraAci, displayName: "Mara", contactName: "Mara")
        await model.start()
        guard case let .results(matches) = model.phase else { return XCTFail("missing contact matches") }
        let view = FindContactsView(model: model) { _ in }
        let size = CGSize(width: 390, height: 68)
        let id = "find-contacts-row"
        func row(_ contact: DiscoveredContact) -> some View {
            view.resultRow(contact, traceID: "\(id)-0")
        }
        let pending = try await BadgeSnapshot.rowAccessibility(row(mara), id: id, size: size)
        XCTAssertEqual(pending.label, "No verification mark. Contact name, Mara")
        XCTAssertEqual(pending.value, "Safety number status unavailable")
        let observation = Task { await model.observeVerification() }
        defer { observation.cancel() }
        _ = try await eventually("verified trust for the visible match") { model.isVerified(mara) == true ? true : nil }
        let contact = try XCTUnwrap(matches.first { $0 == mara })
        let keyless = try XCTUnwrap(matches.first { $0.displayName == Self.keylessName })
        let avatar = CGRect(x: 0, y: 10, width: 48, height: 48)
        let keylessImage = try AccentRender.draw(row(keyless), size: size, scheme: .light)
        try BadgeSnapshot.assertPlainAvatar(keylessImage, avatar: avatar, name: "find-keyless")
        let verified = try await BadgeSnapshot.rowAccessibility(row(contact), id: id, size: size)
        let unverified = try await BadgeSnapshot.rowAccessibility(row(keyless), id: id, size: size)
        XCTAssertNotEqual(verified.label, unverified.label)
        XCTAssertEqual(verified.label, "Safety number verified. Contact name, Mara")
        XCTAssertEqual(unverified.label, "No verification mark. Contact name, \(Self.keylessName)")
        XCTAssertEqual(verified.value, "Marked by you")
        XCTAssertEqual(unverified.value, "Safety number not verified")
        let marked = try AccentRender.draw(row(contact), size: size, scheme: .light)
        try await checkContactsWithoutChats(in: seam)
        _ = try await eventually("visible Find contacts avatar becomes unverified") {
            model.isVerified(contact) == false ? true : nil
        }
        let plain = try AccentRender.draw(row(contact), size: size, scheme: .light)
        try BadgeSnapshot.assertPicker(marked, plain: plain, avatar: avatar, name: "find-contacts")
        XCTAssertEqual(source.requestCount, 0)
        XCTAssertEqual(source.readCount, 2, "one lookup per picker")
        XCTAssertEqual(fixture.server.requests("POST /v1/discovery/numbers").count, 2)
        XCTAssertEqual(try chats.snapshot(ChatListQuery()).entries, before, "opening the pickers created a chat")
    }

    /// MSGR-2.12-IOS: a match the address book has no (or a blank) name for shows the picker placeholder and carries
    /// no contact name, so the placeholder can never be stored as the conversation's name; a named one is trimmed.
    func testANamelessMatchShowsThePlaceholderButCarriesNoContactName() async throws {
        let fixture = try ShellFixture()
        self.fixture = fixture
        let mara = try XCTUnwrap(E164("+442079460958"))
        let joe = try XCTUnwrap(E164("+447700900123"))
        let joeAci = "1a2b3c4d-5e6f-4a7b-8c9d-0e1f2a3b4c5d"
        let maraHash = DiscoveryManager.numberHash(mara, pepper: Self.pepper)
        let joeHash = DiscoveryManager.numberHash(joe, pepper: Self.pepper)
        fixture.server.on("GET /v1/discovery/pepper", .json(200, #"{"pepper":"dGVzdC1wZXBwZXI="}"#))
        fixture.server.on(
            "POST /v1/discovery/numbers",
            .json(
                200,
                #"{"matches":[{"numberHash":"\#(maraHash)","aci":"\#(Self.maraAci)"},"#
                    + #"{"numberHash":"\#(joeHash)","aci":"\#(joeAci)"}]}"#
            )
        )
        let source = ScriptedSource(.authorized, [
            AddressBookContact(displayName: "   ", numbers: ["+44 20 7946 0958"]),
            AddressBookContact(displayName: " Joe Bloggs ", numbers: ["+44 7700 900123"]),
        ])

        let found = try await discovery(source, fixture).discover()

        XCTAssertEqual(Set(found), [
            DiscoveredContact(aci: Self.maraAci, displayName: "Contact on msgr", contactName: nil),
            DiscoveredContact(aci: joeAci, displayName: "Joe Bloggs", contactName: "Joe Bloggs"),
        ])
    }

    func testDeniedOrRestrictedReadsNothingAndSendsNothing() async throws {
        let fixture = try ShellFixture()
        self.fixture = fixture
        for access in [ContactsAccess.denied, .restricted, .notDetermined] {
            let source = ScriptedSource(access, [AddressBookContact(displayName: "Mara", numbers: ["+15550101234"])])
            let found = try await discovery(source, fixture).discover()
            XCTAssertEqual(found, [])
            XCTAssertEqual(source.readCount, 0, "\(access) read the address book")
            XCTAssertEqual(source.requestCount, 0, "\(access) prompted")
        }
        XCTAssertTrue(fixture.server.requests.isEmpty)
    }

    func testAccessIsReadWithoutPromptingAndOnlyAnUndeterminedRequestPrompts() async throws {
        let fixture = try ShellFixture()
        self.fixture = fixture
        let denied = ScriptedSource(.denied, [])
        let live = discovery(denied, fixture)
        let read = await live.access()
        XCTAssertEqual(read, .denied)
        let asked = await live.requestAccess()
        XCTAssertEqual(asked, .denied)
        XCTAssertEqual(denied.requestCount, 0, "a denied permission was re-requested")

        let fresh = ScriptedSource(.notDetermined, [])
        let granted = await discovery(fresh, fixture).requestAccess()
        XCTAssertEqual(granted, .authorized)
        XCTAssertEqual(fresh.requestCount, 1)
    }

    func testTheRegionDefaultsToTheDeviceLocaleThenTheUS() {
        XCTAssertEqual(LiveContactDiscovery.deviceRegion(Locale(identifier: "en_GB")).dialCode, "44")
        XCTAssertEqual(LiveContactDiscovery.deviceRegion(Locale(identifier: "en_ZZ")).dialCode, "1")
    }
}

@MainActor
private extension LiveContactDiscoveryTests {
    func checkContactsWithoutChats(in seam: AddMembersSeamFixture) async throws {
        let model = AddMembersModel(
            conversationID: AddMembersSeamFixture.conversationID, groupName: "Friends", memberCount: 2,
            groups: seam.live
        )
        await model.load()
        model.tab = .contacts
        let ids = model.verificationCandidateIDs
        let observation = Task { await model.observeVerification(for: ids) }
        defer { observation.cancel() }
        let verified = try await eventually("verified contact without a conversation in Add members") {
            model.rows.first { $0.name == "Mara" && $0.isVerified }
        }
        let keyless = try XCTUnwrap(model.rows.first { $0.name == Self.keylessName })
        XCTAssertFalse(keyless.isVerified)
        let size = CGSize(width: 390, height: AddMembersStyle.rowHeight)
        let side = AddMembersStyle.avatarSize
        let avatar = CGRect(x: AddMembersStyle.screenPadding, y: (size.height - side) / 2, width: side, height: side)
        let view = AddMembersRowView(row: verified, action: {})
        let keylessView = AddMembersRowView(row: keyless, action: {})
        let markedRow = try await BadgeSnapshot.rowAccessibility(view, id: "add-members-row-\(verified.id)", size: size)
        let plainRow = try await BadgeSnapshot.rowAccessibility(
            keylessView, id: "add-members-row-\(keyless.id)", size: size
        )
        XCTAssertNotEqual(markedRow.label, plainRow.label)
        XCTAssertEqual(markedRow.label, "Safety number verified. Contact name, Mara, In your contacts")
        XCTAssertEqual(plainRow.label, "No verification mark. Contact name, \(Self.keylessName), In your contacts")
        XCTAssertEqual(markedRow.value, "Marked by you, not selected")
        XCTAssertEqual(plainRow.value, "not selected")
        model.toggle(verified.id)
        let selected = try XCTUnwrap(model.rows.first { $0.id == verified.id })
        let selectedRow = try await BadgeSnapshot.rowAccessibility(
            AddMembersRowView(row: selected, action: {}), id: "add-members-row-\(selected.id)", size: size
        )
        XCTAssertEqual(selectedRow.value, "Marked by you, selected")
        model.toggle(verified.id)
        let keylessImage = try AccentRender.draw(keylessView, size: size, scheme: .light)
        try BadgeSnapshot.assertPlainAvatar(keylessImage, avatar: avatar, name: "add-keyless")
        let marked = try AccentRender.draw(view, size: size, scheme: .light)
        try seam.fixture.setBadgeVerified(false, aci: Self.maraAci)
        let cleared = try await eventually("cleared verification in Add members") {
            model.rows.first { $0.id == verified.id && !$0.isVerified }
        }
        let plain = try AccentRender.draw(AddMembersRowView(row: cleared, action: {}), size: size, scheme: .light)
        try BadgeSnapshot.assertPicker(marked, plain: plain, avatar: avatar, name: "add-members-without-chat")
    }
}
