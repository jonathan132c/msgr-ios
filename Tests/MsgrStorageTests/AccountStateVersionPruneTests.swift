import Foundation
import GRDB
@testable import MsgrStorage
import XCTest

/// MSGR-11.73-IOS: a deleted message takes its `reaction:<id>` / `pin:<id>` last-writer-wins versions with it, on
/// every path that deletes a message row (synced delete, Delete for me, expiry, Report), while other messages' rows and
/// the conversation's `timer:` row stay. Before the fix every one of these rows outlived its message.
final class AccountStateVersionPruneTests: AccountStateStorageTestCase {
    /// `device`'s own text reacted to and pinned locally, so both of its version rows exist; plus a reacted text in a
    /// second chat that no delete below names.
    private func seeded(_ name: String) throws -> (device: Device, bystander: String) {
        let phone = try device(name)
        try phone.messages.recordOwnReaction(
            messageID: phone.outgoing, emoji: "👍", remove: false, localAci: Self.own, at: 250
        )
        try phone.messages.recordOwnPin(messageID: phone.outgoing, unpin: false, at: 251)
        let other = try phone.conversations.openOrCreateDirectConversation(aci: Self.otherPeer)
        let bystander = try phone.messages.insertOutgoing(
            conversationID: other, body: "elsewhere", quote: nil, timestamp: 400
        )
        try phone.messages.recordOwnReaction(
            messageID: bystander, emoji: "🎉", remove: false, localAci: Self.own, at: 401
        )
        XCTAssertEqual(try versions(phone, of: phone.outgoing), 2, "the seed did not stamp both versions")
        return (phone, bystander)
    }

    /// How many `reaction:` / `pin:` version rows name `messageID`.
    private func versions(_ device: Device, of messageID: String) throws -> Int {
        try Fixture.count(
            device.database,
            "SELECT count(*) FROM account_state_versions WHERE key IN ('reaction:' || ?1, 'pin:' || ?1)",
            [messageID]
        )
    }

    private func assertPruned(_ seed: (device: Device, bystander: String), _ path: String) throws {
        let (phone, bystander) = seed
        XCTAssertEqual(
            try Fixture.count(phone.database, "SELECT count(*) FROM messages WHERE id = ?", [phone.outgoing]),
            0,
            "\(path) did not delete the message"
        )
        XCTAssertEqual(try versions(phone, of: phone.outgoing), 0, "\(path) orphaned its versions")
        XCTAssertEqual(try versions(phone, of: bystander), 1, "\(path) pruned another message's version")
    }

    func testASyncedDeletePrunesTheMessagesVersions() throws {
        let seed = try seeded("sync")
        let target = InteractionTarget(timestamp: 200, authorAci: Self.own)

        XCTAssertEqual(try sync(.delete(target: target, timestamp: 300), on: seed.device), .accountStateApplied)

        try assertPruned(seed, "a synced delete")
    }

    func testDeleteForMePrunesTheMessagesVersions() throws {
        let seed = try seeded("delete-for-me")

        try seed.device.messages.deleteForMe(messageID: seed.device.outgoing)

        try assertPruned(seed, "Delete for me")
    }

    func testExpiryPrunesTheMessagesVersions() throws {
        let seed = try seeded("expiry")
        try seed.device.database.queue.write { db in
            try db.execute(sql: "UPDATE messages SET expires_at = 1 WHERE id = ?", arguments: [seed.device.outgoing])
        }

        XCTAssertEqual(try seed.device.messages.deleteExpired(now: Date(timeIntervalSince1970: 1)), [
            seed.device.outgoing,
        ])

        try assertPruned(seed, "expiry")
    }

    func testReportPrunesEveryMessageOfTheChatButKeepsItsTimer() throws {
        let seed = try seeded("report")
        let phone = seed.device
        try phone.messages.recordOwnReaction(
            messageID: phone.incoming, emoji: "❤️", remove: false, localAci: Self.own, at: 260
        )
        try sync(.timer(peerAci: Self.peer, seconds: 3600, timestamp: 270), on: phone)

        try phone.conversations.report(conversationID: phone.conversation, reportedAt: 99)

        try assertPruned(seed, "Report")
        XCTAssertEqual(try versions(phone, of: phone.incoming), 0, "Report orphaned the peer message's version")
        XCTAssertEqual(
            try Fixture.count(
                phone.database,
                "SELECT count(*) FROM account_state_versions WHERE key = ?",
                [AccountStateVersions.timerKey(conversationID: phone.conversation)]
            ),
            1,
            "Report dropped the conversation's timer version, though the conversation stays"
        )
    }

    /// After a prune an older replay naming the deleted message finds nothing: only recorded, nothing invented.
    func testAnOlderReplayAfterAPruneInventsNothing() throws {
        let seed = try seeded("replay")
        let phone = seed.device
        try phone.messages.deleteForMe(messageID: phone.outgoing)
        let target = InteractionTarget(timestamp: 200, authorAci: Self.own)

        let reaction = AccountStateEvent.reaction(
            peerAci: Self.peer, target: target, emoji: "👎", remove: false, timestamp: 100
        )
        let pin = AccountStateEvent.pin(peerAci: Self.peer, target: target, unpin: false, timestamp: 100)

        XCTAssertEqual(try sync(reaction, on: phone), .ignored)
        XCTAssertEqual(try sync(pin, on: phone), .ignored)
        XCTAssertEqual(try probe(phone).reactions, ["\(Self.own):🎉"], "a replay invented a reaction")
        XCTAssertEqual(try probe(phone).pins, 0, "a replay invented a pin")
        XCTAssertEqual(try versions(phone, of: phone.outgoing), 0)
    }
}
