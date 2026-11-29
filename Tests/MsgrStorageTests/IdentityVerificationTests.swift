import Foundation
import GRDB
import LibSignalClient
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-2.7-IOS AC3 / AC4 at the storage layer: a changed key clears the verified flag, records ONE
/// "safety number changed" notice and blocks sending until accepted; accepting is not verifying; the conversation
/// header and the chat-list row read the verified flag only when every device key of the peer is verified.
final class IdentityVerificationTests: XCTestCase {
    private static let peer = "9d0652a3-dcc3-4d11-975f-74d61598733f"
    private static let changedAt = Date(timeIntervalSince1970: 1_800_000_000)

    private var directory: URL?
    private var party: Party?
    private var store: MsgrSignalProtocolStore?
    private let context = NullContext()

    override func setUpWithError() throws {
        let directory = try Fixture.tempDirectory()
        self.directory = directory
        let party = try Fixture.party(name: "alice", in: directory)
        self.party = party
        store = MsgrSignalProtocolStore(
            database: party.database,
            keychain: party.keychain,
            now: { Self.changedAt }
        )
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func requireStore() throws -> MsgrSignalProtocolStore {
        try XCTUnwrap(store)
    }

    private func database() throws -> MsgrDatabase {
        try XCTUnwrap(party).database
    }

    private func address(_ deviceId: UInt32 = 1) throws -> ProtocolAddress {
        try ProtocolAddress(name: Self.peer, deviceId: deviceId)
    }

    private func conversation() throws -> String {
        try ConversationStore(database: database()).openOrCreateDirectConversation(aci: Self.peer)
    }

    private func snapshot(_ conversationID: String) throws -> ConversationSnapshot {
        try MessageStore(database: database()).snapshot(conversationID: conversationID)
    }

    private func chatEntry(_ conversationID: String) throws -> ChatListEntry {
        try XCTUnwrap(
            ConversationStore(database: database()).snapshot(ChatListQuery()).entries.first { $0.id == conversationID }
        )
    }

    private func newKey() -> IdentityKey {
        IdentityKeyPair.generate().identityKey
    }

    private func changeNotices(_ conversationID: String) throws -> [ConversationMessage] {
        try snapshot(conversationID).messages.filter { $0.systemType == .identityChanged }
    }

    // MARK: AC3 — a verified contact's key changes

    func testAVerifiedContactsKeyChangeClearsTheBadgeRecordsOneNoticeAndBlocksSendingUntilAccepted() throws {
        let store = try requireStore()
        let conversationID = try conversation()
        let first = newKey()
        let second = newKey()
        _ = try store.saveIdentity(first, for: address(), context: context)
        try store.setVerified(true, forName: Self.peer)
        XCTAssertTrue(try snapshot(conversationID).isVerified)
        XCTAssertTrue(try chatEntry(conversationID).isVerified)

        XCTAssertEqual(try store.saveIdentity(second, for: address(), context: context), .replacedExisting)

        XCTAssertEqual(try store.contactTrust(forName: Self.peer), .changedUnverified)
        let changed = try snapshot(conversationID)
        XCTAssertFalse(changed.isVerified)
        XCTAssertTrue(changed.safetyNumberChanged)
        XCTAssertFalse(try chatEntry(conversationID).isVerified)
        let notices = try changeNotices(conversationID)
        XCTAssertEqual(notices.count, 1)
        XCTAssertEqual(notices.first?.kind, .system)
        XCTAssertEqual(notices.first?.direction, .incoming)
        XCTAssertNil(notices.first?.body)
        XCTAssertEqual(notices.first?.timestamp, 1_800_000_000_000)
        XCTAssertEqual(try chatEntry(conversationID).unreadCount, 0, "the notice is not an unread message")
        XCTAssertFalse(try store.isTrustedIdentity(second, for: address(), direction: .sending, context: context))

        try store.acceptIdentityChange(forName: Self.peer)

        XCTAssertTrue(try store.isTrustedIdentity(second, for: address(), direction: .sending, context: context))
        let accepted = try snapshot(conversationID)
        XCTAssertFalse(accepted.safetyNumberChanged)
        XCTAssertFalse(accepted.isVerified, "accepting is not verifying")
        XCTAssertEqual(try store.contactTrust(forName: Self.peer), .trustedOnFirstUse)
        XCTAssertEqual(try changeNotices(conversationID).count, 1, "the notice stays in the history")
    }

    func testATrustOnFirstUseContactsKeyChangeAlsoRecordsTheNoticeAndBlocksSending() throws {
        let store = try requireStore()
        let conversationID = try conversation()
        _ = try store.saveIdentity(newKey(), for: address(), context: context)
        XCTAssertEqual(try changeNotices(conversationID).count, 0, "a first key is no change")

        let second = newKey()
        _ = try store.saveIdentity(second, for: address(), context: context)

        XCTAssertEqual(try changeNotices(conversationID).count, 1)
        XCTAssertTrue(try snapshot(conversationID).safetyNumberChanged)
        XCTAssertFalse(try store.isTrustedIdentity(second, for: address(), direction: .sending, context: context))
    }

    func testTheNoticeIsWrittenOncePerNewKeyAcrossDevicesAndNotForAnUnchangedKey() throws {
        let store = try requireStore()
        let conversationID = try conversation()
        let old = newKey()
        let new = newKey()
        _ = try store.saveIdentity(old, for: address(1), context: context)
        _ = try store.saveIdentity(old, for: address(2), context: context)

        _ = try store.saveIdentity(new, for: address(1), context: context)
        _ = try store.saveIdentity(new, for: address(2), context: context)
        _ = try store.saveIdentity(new, for: address(1), context: context)

        XCTAssertEqual(try changeNotices(conversationID).count, 1)
        XCTAssertEqual(try store.identityTrust(for: address(2)), .changedUnverified)
    }

    func testAChangeForAPeerWithoutAConversationWritesNoMessage() throws {
        let store = try requireStore()
        _ = try store.saveIdentity(newKey(), for: address(), context: context)
        _ = try store.saveIdentity(newKey(), for: address(), context: context)

        XCTAssertEqual(try Fixture.count(database(), "SELECT count(*) FROM messages", []), 0)
        XCTAssertEqual(try store.contactTrust(forName: Self.peer), .changedUnverified)
    }

    // MARK: Device rows and the aggregate

    func testANewDeviceWithTheVerifiedKeyInheritsVerifiedAndADifferentKeyDoesNot() throws {
        let store = try requireStore()
        let key = newKey()
        _ = try store.saveIdentity(key, for: address(1), context: context)
        try store.setVerified(true, forName: Self.peer)

        _ = try store.saveIdentity(key, for: address(2), context: context)
        XCTAssertEqual(try store.identityTrust(for: address(2)), .verified)
        XCTAssertEqual(try store.contactTrust(forName: Self.peer), .verified)

        _ = try store.saveIdentity(newKey(), for: address(3), context: context)
        XCTAssertEqual(try store.identityTrust(for: address(3)), .trustedOnFirstUse)
        XCTAssertEqual(try store.contactTrust(forName: Self.peer), .trustedOnFirstUse)
    }

    func testContactTrustAggregatesEveryDeviceRow() throws {
        let store = try requireStore()
        XCTAssertNil(try store.contactTrust(forName: Self.peer))

        let key = newKey()
        _ = try store.saveIdentity(key, for: address(1), context: context)
        _ = try store.saveIdentity(key, for: address(2), context: context)
        XCTAssertEqual(try store.contactTrust(forName: Self.peer), .trustedOnFirstUse)

        try store.markIdentityTrusted(for: address(1))
        XCTAssertEqual(
            try store.contactTrust(forName: Self.peer),
            .trustedOnFirstUse,
            "one verified device is not enough"
        )

        try store.setVerified(true, forName: Self.peer)
        XCTAssertEqual(try store.contactTrust(forName: Self.peer), .verified)

        _ = try store.saveIdentity(newKey(), for: address(2), context: context)
        XCTAssertEqual(try store.contactTrust(forName: Self.peer), .changedUnverified)
    }

    /// MSGR-11.21-IOS: the Verify screen shows the lowest-device-id key's safety number, so marking verified covers
    /// only the rows holding that key; a device with another key keeps the contact unverified.
    func testMarkAsVerifiedLeavesADeviceWithAnotherKeyUnverified() throws {
        let store = try requireStore()
        _ = try store.saveIdentity(newKey(), for: address(1), context: context)
        _ = try store.saveIdentity(newKey(), for: address(2), context: context)

        try store.setVerified(true, forName: Self.peer)

        XCTAssertEqual(try store.identityTrust(for: address(1)), .verified)
        XCTAssertEqual(try store.identityTrust(for: address(2)), .trustedOnFirstUse)
        XCTAssertEqual(try store.contactTrust(forName: Self.peer), .trustedOnFirstUse)
    }

    /// MSGR-11.21-IOS: a changed key on a device the screen did not show stays a pending change (send stays blocked).
    func testMarkAsVerifiedDoesNotLiftAChangeOnADeviceTheScreenDidNotShow() throws {
        let store = try requireStore()
        let shown = newKey()
        let changed = newKey()
        _ = try store.saveIdentity(shown, for: address(1), context: context)
        _ = try store.saveIdentity(shown, for: address(2), context: context)
        _ = try store.saveIdentity(changed, for: address(2), context: context)
        XCTAssertEqual(try store.identityTrust(for: address(2)), .changedUnverified)

        try store.setVerified(true, forName: Self.peer)

        XCTAssertEqual(try store.identityTrust(for: address(1)), .verified)
        XCTAssertEqual(try store.identityTrust(for: address(2)), .changedUnverified)
        XCTAssertEqual(try store.contactTrust(forName: Self.peer), .changedUnverified)
        XCTAssertFalse(try store.isTrustedIdentity(changed, for: address(2), direction: .sending, context: context))
    }

    func testUnmarkingVerifiedLeavesAPendingChangePending() throws {
        let store = try requireStore()
        _ = try store.saveIdentity(newKey(), for: address(1), context: context)
        _ = try store.saveIdentity(newKey(), for: address(2), context: context)
        try store.setVerified(true, forName: Self.peer)
        _ = try store.saveIdentity(newKey(), for: address(2), context: context)

        try store.setVerified(false, forName: Self.peer)

        XCTAssertEqual(try store.identityTrust(for: address(1)), .trustedOnFirstUse)
        XCTAssertEqual(try store.identityTrust(for: address(2)), .changedUnverified)
    }

    // MARK: AC4 — no badge unless verified

    func testOnlyAFullyVerifiedDirectPeerReadsAsVerified() throws {
        let store = try requireStore()
        let conversationID = try conversation()
        let conversations = try ConversationStore(database: database())
        try conversations.ensureNoteToSelf()
        try conversations.insertConversation(NewConversation(id: "group", kind: .group, title: "Team"))

        XCTAssertFalse(try snapshot(conversationID).isVerified, "no key yet")
        XCTAssertFalse(try chatEntry(conversationID).isVerified)

        _ = try store.saveIdentity(newKey(), for: address(), context: context)
        XCTAssertFalse(try snapshot(conversationID).isVerified, "trust on first use")
        XCTAssertFalse(try chatEntry(conversationID).isVerified)
        XCTAssertFalse(try snapshot(conversationID).safetyNumberChanged)

        try store.setVerified(true, forName: Self.peer)
        XCTAssertTrue(try snapshot(conversationID).isVerified)
        XCTAssertTrue(try chatEntry(conversationID).isVerified)

        let entries = try conversations.snapshot(ChatListQuery()).entries
        XCTAssertEqual(entries.filter(\.isVerified).map(\.id), [conversationID], "groups and note to self never are")
    }

    func testChatListEmitsUnverifiedWhenVerifiedKeyIsReplaced() async throws {
        let store = try requireStore()
        let id = try conversation()
        _ = try store.saveIdentity(newKey(), for: address(), context: context)
        try store.setVerified(true, forName: Self.peer)
        let stream = try ConversationStore(database: database()).chatList(ChatListQuery())
        let verified = expectation(description: "chat list shows the verified peer")
        let cleared = expectation(description: "chat list removes the seal after key replacement")
        let consumer = Task {
            var sawVerified = false
            for try await snapshot in stream {
                guard let peer = snapshot.entries.first(where: { $0.id == id }) else { continue }
                if peer.isVerified, !sawVerified {
                    sawVerified = true
                    verified.fulfill()
                } else if sawVerified, !peer.isVerified {
                    cleared.fulfill()
                    return
                }
            }
        }
        defer { consumer.cancel() }
        await fulfillment(of: [verified], timeout: 2)
        _ = try store.saveIdentity(newKey(), for: address(), context: context)
        await fulfillment(of: [cleared], timeout: 2)
        XCTAssertEqual(try changeNotices(id).count, 1)
        XCTAssertFalse(try snapshot(id).isVerified)
        try store.acceptIdentityChange(forName: Self.peer)
        XCTAssertFalse(try chatEntry(id).isVerified)
    }

    /// The header redraws when trust changes: the live conversation stream re-emits on an `identity_keys` write,
    /// awaited on the snapshot itself, bounded at 2 s.
    func testTheConversationStreamEmitsAgainWhenTheContactIsVerified() async throws {
        let store = try requireStore()
        let conversationID = try conversation()
        _ = try store.saveIdentity(newKey(), for: address(), context: context)
        let unverified = expectation(description: "initial unverified snapshot")
        unverified.assertForOverFulfill = false
        let verified = expectation(description: "snapshot after Mark as verified")
        let stream = try MessageStore(database: database()).conversation(conversationID)
        let consumer = Task {
            for try await snapshot in stream {
                if snapshot.isVerified {
                    verified.fulfill()
                    return
                }
                unverified.fulfill()
            }
        }
        defer { consumer.cancel() }
        await fulfillment(of: [unverified], timeout: 2)

        try store.setVerified(true, forName: Self.peer)

        await fulfillment(of: [verified], timeout: 2)
    }
}

// MARK: - MSGR-30.4-IOS — contact verification independent of conversations

extension IdentityVerificationTests {
    func testVerifiedContactLookupIncludesPeerWithoutCreatingAConversation() async throws {
        let store = try requireStore()
        let database = try database()
        try seedVerifiedContact(Self.peer, in: store)
        XCTAssertEqual(try Fixture.count(database, "SELECT count(*) FROM conversations", []), 0)

        let initial = expectation(description: "initial verified set with no conversations")
        let consumer = observeVerifiedContacts(store, expecting: [(initial, [Self.peer])])
        defer { consumer.cancel() }
        await fulfillment(of: [initial], timeout: 2)

        XCTAssertEqual(try Fixture.count(database, "SELECT count(*) FROM conversations", []), 0)
    }

    func testVerifiedContactLookupOmitsKeylessAndMixedTrustContacts() async throws {
        let store = try requireStore()
        let keyless = "00000000-0000-4000-8000-000000000001"
        let mixed = "00000000-0000-4000-8000-000000000002"
        try DiscoveredContactStore(database: database()).replaceMatches([
            DiscoveredMatch(numberHash: "keyless=", aci: keyless),
            DiscoveredMatch(numberHash: "mixed=", aci: mixed),
            DiscoveredMatch(numberHash: "verified=", aci: Self.peer),
        ], now: 1)
        let displayedDevice = try ProtocolAddress(name: mixed, deviceId: 1)
        let otherDevice = try ProtocolAddress(name: mixed, deviceId: 2)
        _ = try store.saveIdentity(newKey(), for: displayedDevice, context: context)
        _ = try store.saveIdentity(newKey(), for: otherDevice, context: context)
        try store.setVerified(true, forName: mixed)
        try seedVerifiedContact(Self.peer, in: store)
        XCTAssertNil(try store.contactTrust(forName: keyless))
        XCTAssertEqual(try store.identityTrust(for: displayedDevice), .verified)
        XCTAssertEqual(try store.identityTrust(for: otherDevice), .trustedOnFirstUse)

        let initial = expectation(description: "initial verified set with only the fully verified contact")
        let consumer = observeVerifiedContacts(store, expecting: [(initial, [Self.peer])])
        defer { consumer.cancel() }
        await fulfillment(of: [initial], timeout: 2)
    }

    func testVerifiedContactLookupUpdatesOneObserverOnClearAndKeyReplacement() async throws {
        let store = try requireStore()
        let control = "00000000-0000-4000-8000-000000000003"
        try seedVerifiedContact(Self.peer, in: store)
        try seedVerifiedContact(control, in: store)

        let initial = expectation(description: "initial verified set with both contacts")
        let cleared = expectation(description: "verified set after clearing verification")
        let reverified = expectation(description: "verified set after re-verification")
        let replaced = expectation(description: "verified set after replacing one verified device key")
        let consumer = observeVerifiedContacts(store, expecting: [
            (initial, [Self.peer, control]),
            (cleared, [control]),
            (reverified, [Self.peer, control]),
            (replaced, [control]),
        ])
        defer { consumer.cancel() }
        await fulfillment(of: [initial], timeout: 2)

        try store.setVerified(false, forName: Self.peer)
        await fulfillment(of: [cleared], timeout: 2)

        try store.setVerified(true, forName: Self.peer)
        await fulfillment(of: [reverified], timeout: 2)

        let device = try address(2)
        XCTAssertEqual(try store.saveIdentity(newKey(), for: device, context: context), .replacedExisting)
        XCTAssertEqual(try store.identityTrust(for: device), .changedUnverified)
        await fulfillment(of: [replaced], timeout: 2)
    }

    private func seedVerifiedContact(_ aci: String, in store: MsgrSignalProtocolStore) throws {
        let key = newKey()
        for deviceID: UInt32 in [1, 2] {
            let device = try ProtocolAddress(name: aci, deviceId: deviceID)
            _ = try store.saveIdentity(key, for: device, context: context)
        }
        try store.setVerified(true, forName: aci)
    }

    private func observeVerifiedContacts(
        _ store: MsgrSignalProtocolStore,
        expecting emissions: [(signal: XCTestExpectation, addresses: Set<String>)]
    ) -> Task<Void, Never> {
        let stream = store.verifiedContactACIs()
        return Task {
            var iterator = stream.makeAsyncIterator()
            do {
                for (signal, addresses) in emissions {
                    let actual = try await iterator.next()
                    XCTAssertEqual(actual, addresses, signal.description)
                    signal.fulfill()
                }
            } catch {
                XCTFail("Verified contact observation failed: \(error)")
            }
        }
    }
}
