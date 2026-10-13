import Foundation
import LibSignalClient
import MsgrAPI
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-2.7-IOS AC3 end to end: Alice verified Bob; Bob re-registers with a new identity key. Whether Alice learns
/// the new key from Bob's next message (receive path) or from a fetched bundle (send path), her conversation shows
/// the "safety number changed" notice, the badge is gone, and her next send is refused (`.untrustedIdentity`) until
/// she accepts the change — after which it goes through, still unverified.
final class SafetyNumberChangeTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func changeNotices(_ party: MessagingParty, _ conversationID: String) throws -> Int {
        try party.messages.snapshot(conversationID: conversationID).messages
            .filter { $0.systemType == .identityChanged }
            .count
    }

    func testAKeyChangeLearnedFromAnIncomingMessageShowsTheNoticeAndBlocksSendingUntilAccepted() async throws {
        let root = try XCTUnwrap(directory)
        let alice = try MessagingFixture.party("alice", in: root)
        let bob = try MessagingFixture.party("bob", in: root)
        try await MessagingFixture.connect(alice, to: bob, upload: MessagingFixture.publish(bob))
        let conversation = try alice.conversations.openOrCreateDirectConversation(aci: bob.aci)
        try await alice.sender.sendText(conversationID: conversation, body: "hello")
        _ = try await bob.processor.process(MessagingFixture.lastEnvelope(from: alice, to: bob))
        try alice.party.store.setVerified(true, forName: bob.aci)
        XCTAssertTrue(try alice.messages.snapshot(conversationID: conversation).isVerified)

        // Bob re-registers: same aci, a new identity key, a fresh database; he messages Alice.
        let reregistered = try MessagingFixture.party("bob-new", in: root, aci: bob.aci)
        try await MessagingFixture.connect(reregistered, to: alice, upload: MessagingFixture.publish(alice))
        let bobConversation = try reregistered.conversations.openOrCreateDirectConversation(aci: alice.aci)
        try await reregistered.sender.sendText(conversationID: bobConversation, body: "new phone")
        let outcome = try await alice.processor.process(MessagingFixture.lastEnvelope(from: reregistered, to: alice))
        guard case .storedText = outcome else { return XCTFail("unexpected \(outcome)") }

        let changed = try alice.messages.snapshot(conversationID: conversation)
        XCTAssertEqual(try changeNotices(alice, conversation), 1)
        XCTAssertFalse(changed.isVerified)
        XCTAssertTrue(changed.safetyNumberChanged)
        XCTAssertTrue(changed.messages.contains { $0.body == "new phone" }, "receiving is never refused")

        let sentBefore = try alice.batches(to: bob.aci).count
        do {
            try await alice.sender.sendText(conversationID: conversation, body: "is this you?")
            XCTFail("the send was not blocked")
        } catch {
            XCTAssertEqual(error, .untrustedIdentity)
        }
        XCTAssertEqual(try alice.batches(to: bob.aci).count, sentBefore, "nothing left the device")

        try alice.party.store.acceptIdentityChange(forName: bob.aci)

        try await alice.sender.sendText(conversationID: conversation, body: "ok")
        XCTAssertEqual(try alice.batches(to: bob.aci).count, sentBefore + 1)
        let accepted = try alice.messages.snapshot(conversationID: conversation)
        XCTAssertFalse(accepted.safetyNumberChanged)
        XCTAssertFalse(accepted.isVerified, "accepting is not verifying")
    }

    func testAKeyChangeFirstSeenInAFetchedBundleIsRecordedNotTrusted() async throws {
        let root = try XCTUnwrap(directory)
        let alice = try MessagingFixture.party("alice", in: root)
        let oldBob = IdentityKeyPair.generate()
        let bob = try MessagingFixture.party("bob", in: root)
        let conversation = try alice.conversations.openOrCreateDirectConversation(aci: bob.aci)
        let address = try ProtocolAddress(name: bob.aci, deviceId: 1)
        _ = try alice.party.store.saveIdentity(oldBob.identityKey, for: address, context: NullContext())
        try alice.party.store.setVerified(true, forName: bob.aci)
        try await MessagingFixture.connect(alice, to: bob, upload: MessagingFixture.publish(bob))

        do {
            try await alice.sender.sendText(conversationID: conversation, body: "hello")
            XCTFail("the send was not blocked")
        } catch {
            XCTAssertEqual(error, .untrustedIdentity)
        }

        XCTAssertEqual(
            try alice.party.store.identity(for: address, context: NullContext()),
            bob.party.identity.identityKey
        )
        XCTAssertEqual(try alice.party.store.contactTrust(forName: bob.aci), .changedUnverified)
        XCTAssertEqual(try changeNotices(alice, conversation), 1)
        XCTAssertTrue(try alice.messages.snapshot(conversationID: conversation).safetyNumberChanged)
        XCTAssertTrue(try alice.batches(to: bob.aci).isEmpty)

        // A retry before accepting is refused again and records no second notice.
        do {
            try await alice.sender.sendText(conversationID: conversation, body: "again")
            XCTFail("the send was not blocked")
        } catch {
            XCTAssertEqual(error, .untrustedIdentity)
        }
        XCTAssertEqual(try changeNotices(alice, conversation), 1)

        try alice.party.store.acceptIdentityChange(forName: bob.aci)
        try await alice.sender.sendText(conversationID: conversation, body: "ok")
        XCTAssertEqual(try alice.batches(to: bob.aci).count, 1)
    }
}
