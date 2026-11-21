import Foundation
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-23.14-IOS: "My story" goes to every aci with an accepted, unblocked direct conversation — never a request, a
/// blocked peer, a group, Note to Self or this account itself.
final class StoryAudienceTests: XCTestCase {
    private static let own = "00000000-0000-4000-8000-000000000001"
    private var directory: URL?
    private var database: MsgrDatabase?

    override func setUpWithError() throws {
        let directory = try Fixture.tempDirectory()
        self.directory = directory
        database = try MsgrDatabase.open(at: Fixture.databaseURL(in: directory), keychain: InMemoryKeychain())
    }

    override func tearDownWithError() throws {
        try database?.close()
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testTheAudienceIsExactlyTheAcceptedUnblockedDirectPeers() throws {
        let database = try XCTUnwrap(database)
        let store = ConversationStore(database: database)
        try store.ensureNoteToSelf()
        for name in ["mara", "jonas", "dad"] {
            try direct(store, name)
        }
        try direct(store, "blocked")
        try store.setBlocked(true, conversationID: "blocked")
        try direct(store, "pending", request: true)
        try direct(store, "own", aci: Self.own)
        try store.insertConversation(NewConversation(
            id: "group", kind: .group, title: "Tenants Union", recipientAci: Self.aci("group")
        ))

        let audience = try MessageStore(database: database).storyAudience(excludingAci: Self.own.uppercased())

        XCTAssertEqual(audience, [Self.aci("dad"), Self.aci("jonas"), Self.aci("mara")].sorted())
    }

    func testNoConversationsMeansNoAudience() throws {
        XCTAssertEqual(try MessageStore(database: XCTUnwrap(database)).storyAudience(excludingAci: Self.own), [])
    }

    private static func aci(_ name: String) -> String {
        var hex = Array(name.utf8.map { String(format: "%02x", $0) }.joined().prefix(12))
        while hex.count < 12 {
            hex.append("0")
        }
        return "22222222-2222-4222-8222-" + String(hex)
    }

    private func direct(_ store: ConversationStore, _ id: String, request: Bool = false, aci: String? = nil) throws {
        try store.insertConversation(NewConversation(
            id: id, kind: .direct, title: id, recipientAci: aci ?? Self.aci(id), isMessageRequest: request
        ))
    }
}
