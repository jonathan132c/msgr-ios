import Foundation
import GRDB
import MsgrCore
@testable import MsgrStorage
import XCTest

/// MSGR-7.5-IOS: the account-state apply (`MessageStore.apply(.accountState(…))`) over real encrypted temp databases —
/// last-writer-wins convergence in either order, equal-timestamp tie-breaks, exactly-once replays and nothing invented
/// for a missing target. The producer-side queue is AccountStateStorePublicationTests'.
final class MessageStoreAccountStateSyncTests: AccountStateStorageTestCase {
    /// One conflicting pair (older, newer) of a last-writer-wins kind.
    private struct Conflict {
        let name: String
        let older: AccountStateEvent
        let newer: AccountStateEvent
    }

    private static func privacy(_ on: Bool, timer: Int) -> SyncedPrivacy {
        SyncedPrivacy(readReceipts: on, typingIndicators: !on, linkPreviews: on, defaultTimerSeconds: timer)
    }

    private static func folder(_ name: String, members: [String]) -> [SyncedFolder] {
        [SyncedFolder(id: folderID, name: name, memberAcis: members, memberGroupIds: [])]
    }

    /// Every last-writer-wins kind's conflicting pair.
    private func conflicts() -> [Conflict] {
        let incoming = InteractionTarget(timestamp: 100, authorAci: Self.peer)
        let own = InteractionTarget(timestamp: 200, authorAci: Self.own)
        let peer = Self.peer
        return [
            Conflict(
                name: "reaction",
                older: .reaction(peerAci: peer, target: incoming, emoji: "👍", remove: false, timestamp: 300),
                newer: .reaction(peerAci: peer, target: incoming, emoji: "🎉", remove: false, timestamp: 301)
            ),
            Conflict(
                name: "reaction removed",
                older: .reaction(peerAci: peer, target: incoming, emoji: "👍", remove: false, timestamp: 300),
                newer: .reaction(peerAci: peer, target: incoming, emoji: "👍", remove: true, timestamp: 302)
            ),
            Conflict(
                name: "pin",
                older: .pin(peerAci: peer, target: own, unpin: true, timestamp: 300),
                newer: .pin(peerAci: peer, target: own, unpin: false, timestamp: 303)
            ),
            Conflict(
                name: "edit",
                older: .edit(peerAci: peer, targetTimestamp: 200, body: "first edit", timestamp: 300),
                newer: .edit(peerAci: peer, targetTimestamp: 200, body: "second edit", timestamp: 304)
            ),
            Conflict(
                name: "timer",
                older: .timer(peerAci: peer, seconds: 3600, timestamp: 300),
                newer: .timer(peerAci: peer, seconds: 0, timestamp: 305)
            ),
            Conflict(
                name: "block",
                older: .block(peerAci: peer, blocked: true, timestamp: 300),
                newer: .block(peerAci: peer, blocked: false, timestamp: 306)
            ),
            Conflict(
                name: "folders",
                older: .folders(Self.folder("Work", members: []), timestamp: 300),
                newer: .folders(Self.folder("Family", members: [peer]), timestamp: 307)
            ),
            Conflict(
                name: "privacy",
                older: .privacy(Self.privacy(false, timer: 0), timestamp: 300),
                newer: .privacy(Self.privacy(true, timer: 60), timestamp: 308)
            ),
        ]
    }

    // MARK: - Ordering

    func testEveryLastWriterWinsKindConvergesWhicheverOrderItArrivesIn() throws {
        for (index, pair) in conflicts().enumerated() {
            let forward = try device("forward-\(index)")
            let backward = try device("backward-\(index)")
            let newerOnly = try device("newer-\(index)")

            try sync(pair.older, on: forward)
            try sync(pair.newer, on: forward)
            try sync(pair.newer, on: backward)
            XCTAssertEqual(try sync(pair.older, on: backward), .ignored, "\(pair.name): the older change won late")
            try sync(pair.newer, on: newerOnly)

            XCTAssertEqual(try probe(forward), try probe(backward), "\(pair.name) diverged by arrival order")
            XCTAssertEqual(try probe(forward), try probe(newerOnly), "\(pair.name) is not the newer change's state")
        }
    }

    func testEqualTimestampsBreakTheTieTheSameWayOnEveryDevice() throws {
        let target = InteractionTarget(timestamp: 100, authorAci: Self.peer)
        let thumbs = AccountStateEvent.reaction(
            peerAci: Self.peer,
            target: target,
            emoji: "👍",
            remove: false,
            timestamp: 9
        )
        let party = AccountStateEvent.reaction(
            peerAci: Self.peer,
            target: target,
            emoji: "🎉",
            remove: false,
            timestamp: 9
        )
        let first = try device("first")
        let second = try device("second")

        try sync(thumbs, on: first)
        try sync(party, on: first)
        try sync(party, on: second)
        try sync(thumbs, on: second)

        XCTAssertEqual(try probe(first), try probe(second))
        XCTAssertEqual(try probe(first).reactions, ["\(Self.own):👍"], "the UTF-8-later value must win the tie")
    }

    func testALocalChangeIsNeverUndoneByAnOlderSyncedOne() throws {
        let phone = try device("phone")
        try phone.messages.recordOwnReaction(
            messageID: phone.incoming, emoji: "❤️", remove: false, localAci: Self.own, at: 500
        )

        let older = AccountStateEvent.reaction(
            peerAci: Self.peer,
            target: InteractionTarget(timestamp: 100, authorAci: Self.peer),
            emoji: "👎",
            remove: false,
            timestamp: 400
        )

        XCTAssertEqual(try sync(older, on: phone), .ignored)
        XCTAssertEqual(try probe(phone).reactions, ["\(Self.own):❤️"])
    }

    // MARK: - Exactly once

    func testADuplicateGuidAndAReplayUnderANewGuidChangeNothingMore() throws {
        let phone = try device("phone")
        let guid = UUID().uuidString
        let timer = AccountStateEvent.timer(peerAci: Self.peer, seconds: 3600, timestamp: 300)

        XCTAssertEqual(try sync(timer, on: phone, guid: guid), .accountStateApplied)
        let applied = try probe(phone)
        XCTAssertEqual(try sync(timer, on: phone, guid: guid), .duplicate)
        XCTAssertEqual(try sync(timer, on: phone), .ignored, "a replayed payload applied twice")

        XCTAssertEqual(try probe(phone), applied)
        XCTAssertEqual(applied.timer, 3600)
        XCTAssertEqual(try rowCount(phone), 3, "exactly one timer system row next to the two seeded texts")
    }

    func testReadMovesForwardOnlyAndRecountsTheUnreadMessages() throws {
        let phone = try device("phone")
        XCTAssertEqual(try probe(phone).unread, 1)

        let read = AccountStateEvent.messageState(authorAci: Self.peer, timestamps: [100], read: true, timestamp: 400)
        let delivered = AccountStateEvent.messageState(
            authorAci: Self.peer, timestamps: [100], read: false, timestamp: 401
        )

        XCTAssertEqual(try sync(read, on: phone), .accountStateApplied)
        XCTAssertEqual(try sync(delivered, on: phone), .ignored, "delivered lowered a read row")
        XCTAssertEqual(try sync(read, on: phone), .ignored)
        let state = try probe(phone)
        XCTAssertEqual(state.status, "read")
        XCTAssertEqual(state.unread, 0)
    }

    func testAChangeNamingNothingHeldHereIsOnlyRecorded() throws {
        let phone = try device("phone")
        let before = try probe(phone)
        let stranger = "9d8c7b6a-5f4e-4d3c-8b2a-1f0e9d8c7b6a"
        let ghost = InteractionTarget(timestamp: 999, authorAci: Self.peer)
        let events: [AccountStateEvent] = [
            .reaction(peerAci: Self.peer, target: ghost, emoji: "👍", remove: false, timestamp: 300),
            .pin(peerAci: Self.peer, target: ghost, unpin: false, timestamp: 300),
            .edit(peerAci: Self.peer, targetTimestamp: 999, body: "x", timestamp: 300),
            .timer(peerAci: stranger, seconds: 60, timestamp: 300),
            .delete(target: ghost, timestamp: 300),
            .messageState(authorAci: Self.peer, timestamps: [999], read: true, timestamp: 300),
            .block(peerAci: stranger, blocked: false, timestamp: 300),
        ]
        for event in events {
            let guid = UUID().uuidString
            XCTAssertEqual(try sync(event, on: phone, guid: guid), .ignored, "\(event)")
            XCTAssertTrue(try phone.messages.isProcessed(guid: guid), "the guid of \(event) was not recorded")
        }
        XCTAssertEqual(try probe(phone), before, "a change naming nothing invented state")
        XCTAssertEqual(try Fixture.count(phone.database, "SELECT count(*) FROM conversations", []), 1)
    }

    func testAnAccountDeleteRemovesTheNamedMessageWithItsInteractions() throws {
        let phone = try device("phone")
        try phone.messages.recordOwnReaction(
            messageID: phone.outgoing, emoji: "👍", remove: false, localAci: Self.own, at: 250
        )

        let target = InteractionTarget(timestamp: 200, authorAci: Self.own)
        let outcome = try sync(.delete(target: target, timestamp: 300), on: phone)

        XCTAssertEqual(outcome, .accountStateApplied)
        let state = try probe(phone)
        XCTAssertNil(state.body, "this account's own message survived its account-wide delete")
        XCTAssertEqual(state.reactions, [])
        XCTAssertEqual(try rowCount(phone), 1)
    }

    /// MSGR-11.73-IOS: the wire names an own message by timestamp alone, so two own texts at that millisecond in two
    /// chats cannot be told apart — neither is deleted (before the fix both were), the change is only recorded.
    func testAnAmbiguousOwnDeleteRemovesNothingAndIsOnlyRecorded() throws {
        let phone = try device("phone")
        let other = try phone.conversations.openOrCreateDirectConversation(aci: Self.otherPeer)
        let twin = try phone.messages.insertOutgoing(conversationID: other, body: "same ms", quote: nil, timestamp: 200)
        let guid = UUID().uuidString

        let target = InteractionTarget(timestamp: 200, authorAci: Self.own)
        let outcome = try sync(.delete(target: target, timestamp: 300), on: phone, guid: guid)

        XCTAssertEqual(outcome, .ignored)
        XCTAssertTrue(try phone.messages.isProcessed(guid: guid), "the ambiguous delete was not recorded")
        for id in [phone.outgoing, twin] {
            XCTAssertEqual(
                try Fixture.count(phone.database, "SELECT count(*) FROM messages WHERE id = ?", [id]),
                1,
                "an own text the account never named was deleted"
            )
        }
    }

    func testAnInvalidFolderListChangesNothing() throws {
        let phone = try device("phone")
        let duplicateNames = Self.folder("Work", members: []) + [
            SyncedFolder(id: "22222222-2222-4333-8444-555555555555", name: "work", memberAcis: [], memberGroupIds: []),
        ]
        XCTAssertFalse(AccountStateStore.isValid(duplicateNames))
        XCTAssertEqual(try sync(.folders(duplicateNames, timestamp: 300), on: phone), .ignored)
        XCTAssertEqual(try probe(phone).folders, [])
    }
}
