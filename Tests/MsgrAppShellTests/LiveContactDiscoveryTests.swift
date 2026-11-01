import Foundation
import MsgrAPI
@testable import MsgrAppShell
import MsgrChatsFeature
import MsgrCore
import MsgrStorage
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
            store: { DiscoveredContactStore(database: database) },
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
