import Foundation
import LibSignalClient
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-11.218-IOS (a MSGR-31.12-IOS review nit): the camera's safety number scan reads its candidates with one narrow
/// query — exactly the chat list's accepted, unblocked direct conversations, in its order — and compares a scanned code
/// against them with ONE read of the local identity key, writing nothing.
final class SafetyScanTests: XCTestCase {
    private var directory: URL?
    private let context = NullContext()

    override func setUpWithError() throws {
        directory = try Fixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    // MARK: Candidates

    /// Parity with the chat-list snapshot the scan used before: its direct, unblocked entries, in its order — never a
    /// group, Note to Self, a message request or a blocked chat — and `limit` caps the read.
    func testTheCandidatesAreTheChatListsUnblockedDirectChatsInItsOrder() throws {
        let party = try Fixture.party(name: UUID().uuidString.lowercased(), in: XCTUnwrap(directory))
        let store = ConversationStore(database: party.database)
        try store.ensureNoteToSelf()
        try store.insertConversation(NewConversation(id: "old", kind: .direct, title: "Old", recipientAci: aci()))
        try store.insertConversation(
            NewConversation(id: "pinned", kind: .direct, title: nil, recipientAci: aci(), pinned: true)
        )
        try store.insertConversation(NewConversation(id: "group", kind: .group, title: "Group"))
        try store.insertConversation(
            NewConversation(id: "request", kind: .direct, title: "Req", recipientAci: aci(), isMessageRequest: true)
        )
        try store.insertConversation(NewConversation(id: "blocked", kind: .direct, title: "B", recipientAci: aci()))
        try store.setBlocked(true, conversationID: "blocked")
        try store.insertConversation(NewConversation(id: "recent", kind: .direct, title: "Recent", recipientAci: aci()))
        try store.insertMessage(NewMessage(id: "m1", conversationID: "recent", timestamp: 1000, body: "hi"))

        let candidates = try store.safetyScanCandidates(limit: 10)
        let snapshot = try store.snapshot(ChatListQuery()).entries.filter { $0.kind == .direct && !$0.isBlocked }

        XCTAssertEqual(candidates.map(\.id), snapshot.map(\.id))
        XCTAssertEqual(candidates.map(\.title), snapshot.map(\.title))
        XCTAssertEqual(candidates.map(\.id), ["pinned", "recent", "old"])
        XCTAssertEqual(try store.safetyScanCandidates(limit: 2).map(\.id), ["pinned", "recent"])
    }

    // MARK: Compare

    /// Three conversations, the match last: the local identity key is read once; the match is found; nothing writes.
    func testFirstMatchReadsTheLocalIdentityOnceAndWritesNothing() throws {
        let root = try XCTUnwrap(directory)
        let alice = try Fixture.party(name: UUID().uuidString.lowercased(), in: root)
        let conversations = ConversationStore(database: alice.database)
        var ids: [String] = []
        var bob: Party?
        for index in 0 ..< 3 {
            let name = UUID().uuidString.lowercased()
            let peer = try Fixture.party(name: name, in: root.appendingPathComponent("\(index)"))
            try ids.append(conversations.openOrCreateDirectConversation(aci: peer.address.name))
            _ = try alice.store.saveIdentity(peer.identity.identityKey, for: peer.address, context: context)
            bob = peer
        }
        let peer = try XCTUnwrap(bob)
        _ = try peer.store.saveIdentity(alice.identity.identityKey, for: alice.address, context: context)
        let peerConversation = try ConversationStore(database: peer.database)
            .openOrCreateDirectConversation(aci: alice.address.name)
        let theirs = try SafetyNumberStore(database: peer.database, keychain: peer.keychain)
            .safetyNumber(conversationID: peerConversation, localAci: peer.address.name)
        let counting = CountingIdentityKeychain(alice.keychain)
        let trustBefore = try alice.store.contactTrust(forName: peer.address.name)

        let matched = try SafetyNumberStore(database: alice.database, keychain: counting)
            .firstMatch(scanned: theirs.scannable, conversationIDs: ids, localAci: alice.address.name)

        XCTAssertEqual(matched, ids.last)
        XCTAssertEqual(counting.identityReads, 1, "the identity key was read per conversation")
        XCTAssertEqual(try alice.store.contactTrust(forName: peer.address.name), trustBefore, "a compare wrote")
        XCTAssertNil(
            try SafetyNumberStore(database: alice.database, keychain: alice.keychain)
                .firstMatch(scanned: Data([0x01]), conversationIDs: ids + ["missing"], localAci: alice.address.name),
            "garbage or an unknown conversation matched"
        )
    }

    private func aci() -> String {
        UUID().uuidString.lowercased()
    }
}

/// A Keychain over `inner` counting identity key pair reads.
private final class CountingIdentityKeychain: KeychainStoring, @unchecked Sendable {
    private let lock = NSLock()
    private let inner: any KeychainStoring
    private var reads = 0

    init(_ inner: any KeychainStoring) {
        self.inner = inner
    }

    var identityReads: Int {
        lock.withLock { reads }
    }

    func set(_ data: Data, account: String) throws(KeychainError) {
        try inner.set(data, account: account)
    }

    func get(account: String) throws(KeychainError) -> Data? {
        if account == KeychainItem.identityKeyPair.rawValue {
            lock.withLock { reads += 1 }
        }
        return try inner.get(account: account)
    }

    func delete(account: String) throws(KeychainError) {
        try inner.delete(account: account)
    }
}
