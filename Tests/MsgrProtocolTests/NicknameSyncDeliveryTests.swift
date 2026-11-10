import Foundation
import GRDB
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-18.5-IOS AC4 / AC5 / AC6 over the MSGR-7.5-IOS linked account (real stores, real LibSignalClient sessions, the
/// recording fake relay): a saved nickname leaves as exactly ONE own-account `sync` batch and nothing addressed to the
/// peer; an incoming `nicknameSync` applies only from the own aci and only when strictly newer; and the nickname never
/// reaches stdout, stderr or the unified log.
final class NicknameSyncDeliveryTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// `party`'s stored nickname for `aci` and its change's timestamp.
    private static func stored(_ party: MessagingParty, aci: String) throws -> (String?, Int64?) {
        try AccountStateFixture.query(party) { db in
            let row = try Row.fetchOne(
                db,
                sql: "SELECT nickname, nickname_updated_at FROM peer_profiles WHERE aci = ?",
                arguments: [aci]
            )
            return (row?["nickname"], row?["nickname_updated_at"])
        }
    }

    private static func title(_ party: MessagingParty, chat: String) throws -> String? {
        try AccountStateFixture.query(party) { db in
            try String.fetchOne(db, sql: "SELECT title FROM conversations WHERE id = ?", arguments: [chat])
        }
    }

    // MARK: AC4

    func testSavingANicknameSendsExactlyOneOwnSyncEnvelopeAndNothingToThePeer() async throws {
        let account = try await AccountStateFixture.account(in: XCTUnwrap(directory))
        let phone = account.phone
        let publisher = AccountStatePublisher(sender: phone.sender, store: AccountStateStore(database: phone.database))
        await publisher.publishPending()
        let ownBefore = try phone.batches(to: phone.aci).count
        let peerBefore = try phone.batches(to: account.bob.aci).count

        let emitted = try await AccountStateFixture.phoneEmits(account) {
            try PeerProfileStore(database: phone.database).setNickname(
                conversationID: account.phoneChat,
                nickname: XCTUnwrap(ContactNickname("Mars")),
                now: 1_767_225_600_000
            )
            await publisher.publishPending()
        }

        XCTAssertEqual(try phone.batches(to: phone.aci).count - ownBefore, 1, "not exactly one own-account batch")
        XCTAssertEqual(try phone.batches(to: account.bob.aci).count - peerBefore, 0, "the peer was told")
        let batch = try XCTUnwrap(phone.batches(to: phone.aci).last)
        XCTAssertEqual(batch.messages.count, 1, "one linked device must receive exactly one envelope")
        XCTAssertEqual(batch.messages.map(\.destinationDeviceId), [2], "the sender must not receive its own copy")
        XCTAssertEqual(Set(batch.messages.map(\.type)), ["sync"])
        XCTAssertEqual(emitted.count, 1)
        // The linked device decrypts the production bytes and applies exactly the nicknameSync document.
        let outcome = try await account.peer.processor.process(XCTUnwrap(emitted.first))
        XCTAssertEqual(outcome, .applied(.accountStateApplied))
        let peerStored = try Self.stored(account.peer, aci: account.bob.aci)
        XCTAssertEqual(peerStored.0, "Mars")
        XCTAssertEqual(peerStored.1, 1_767_225_600_000)
        XCTAssertEqual(try Self.title(account.peer, chat: account.peerChat), "Mars")
        // Sent: the queue is empty, so a second look sends nothing more.
        let again = try await AccountStateFixture.phoneEmits(account) { await publisher.publishPending() }
        XCTAssertEqual(again, [])
    }

    // MARK: AC5

    func testANicknameFromTheOwnAciIsAppliedAndRetitlesTheChat() async throws {
        let account = try await AccountStateFixture.account(in: XCTUnwrap(directory))
        let document = ContentDocument.accountState(
            .nicknameSync(timestamp: 2000, peerAci: account.bob.aci, nickname: "Mars")
        )
        let envelope = try await AccountStateFixture.peerSends(document, timestamp: 2000, in: account)
        let outcome = try await account.phone.processor.process(envelope)
        XCTAssertEqual(outcome, .applied(.accountStateApplied))
        let stored = try Self.stored(account.phone, aci: account.bob.aci)
        XCTAssertEqual(stored.0, "Mars")
        XCTAssertEqual(stored.1, 2000)
        XCTAssertEqual(try Self.title(account.phone, chat: account.phoneChat), "Mars")
        // An applied change is never echoed back.
        let echoed = try AccountStateFixture.query(account.phone) { db in
            try Int.fetchOne(db, sql: "SELECT count(*) FROM account_state_outbox WHERE kind = 'nickname'") ?? 0
        }
        XCTAssertEqual(echoed, 0)
    }

    func testANewerIncomingNicknameSupersedesAnUnsentLocalChangeWithoutEchoingIt() async throws {
        let account = try await AccountStateFixture.account(in: XCTUnwrap(directory))
        let phone = account.phone
        let publisher = AccountStatePublisher(sender: phone.sender, store: AccountStateStore(database: phone.database))
        await publisher.publishPending()
        try PeerProfileStore(database: phone.database).setNickname(
            conversationID: account.phoneChat, nickname: XCTUnwrap(ContactNickname("Mars")), now: 2000
        )
        let incoming = ContentDocument.accountState(
            .nicknameSync(timestamp: 2001, peerAci: account.bob.aci, nickname: "Zed")
        )
        let envelope = try await AccountStateFixture.peerSends(incoming, timestamp: 2001, in: account)

        let outcome = try await phone.processor.process(envelope)

        XCTAssertEqual(outcome, .applied(.accountStateApplied))
        let stored = try Self.stored(phone, aci: account.bob.aci)
        XCTAssertEqual(stored.0, "Zed")
        XCTAssertEqual(stored.1, 2001)
        XCTAssertEqual(try Self.title(phone, chat: account.phoneChat), "Zed")
        let ownBefore = try phone.batches(to: phone.aci).count
        let peerBefore = try phone.batches(to: account.bob.aci).count
        let completed = await publisher.publishPending()
        XCTAssertEqual(completed, 0, "an incoming nickname was republished through the older local queue entry")
        XCTAssertEqual(try phone.batches(to: phone.aci).count, ownBefore)
        XCTAssertEqual(try phone.batches(to: account.bob.aci).count, peerBefore)
    }

    func testTheSameDocumentFromAnotherAciIsRefusedBeforeDecrypting() async throws {
        let account = try await AccountStateFixture.account(in: XCTUnwrap(directory))
        let titleBefore = try Self.title(account.phone, chat: account.phoneChat)
        let document = ContentDocument.accountState(
            .nicknameSync(timestamp: 2000, peerAci: account.bob.aci, nickname: "Mars")
        )
        let envelope = IncomingEnvelope(
            guid: UUID().uuidString.lowercased(),
            type: "sync",
            sourceAci: account.bob.aci,
            sourceDeviceId: 1,
            timestamp: 5,
            content: ContentPadding.pad(document.encoded())
        )
        do {
            _ = try await account.phone.processor.process(envelope)
            XCTFail("a foreign nicknameSync was accepted")
        } catch {
            XCTAssertEqual(error, .unsupportedEnvelopeType)
        }
        let stored = try Self.stored(account.phone, aci: account.bob.aci)
        XCTAssertNil(stored.0)
        XCTAssertNil(stored.1)
        XCTAssertEqual(try Self.title(account.phone, chat: account.phoneChat), titleBefore)
    }

    func testAnOlderOrEqualTimestampIsIgnoredWhateverItsValue() async throws {
        let account = try await AccountStateFixture.account(in: XCTUnwrap(directory))
        let bob = account.bob.aci
        func send(_ nickname: String, at timestamp: Int64) async throws -> EnvelopeOutcome {
            let document = ContentDocument.accountState(
                .nicknameSync(timestamp: timestamp, peerAci: bob, nickname: nickname)
            )
            let envelope = try await AccountStateFixture.peerSends(document, timestamp: timestamp, in: account)
            return try await account.phone.processor.process(envelope)
        }
        let applied = try await send("Mars", at: 2000)
        XCTAssertEqual(applied, .applied(.accountStateApplied))
        // Older: ignored.
        let older = try await send("Old", at: 1999)
        XCTAssertEqual(older, .applied(.ignored))
        // Equal, with a value that sorts AFTER "Mars" by UTF-8 bytes: the MSGR-7.5-IOS tie-break would take it; the
        // nickname rule ignores every equal timestamp.
        XCTAssertTrue("Mars".utf8.lexicographicallyPrecedes("Zed".utf8))
        let equal = try await send("Zed", at: 2000)
        XCTAssertEqual(equal, .applied(.ignored))
        // An equal-timestamp removal is ignored too.
        let equalRemove = try await send("", at: 2000)
        XCTAssertEqual(equalRemove, .applied(.ignored))
        let stored = try Self.stored(account.phone, aci: bob)
        XCTAssertEqual(stored.0, "Mars")
        XCTAssertEqual(stored.1, 2000)
        // A strictly newer removal applies and the title falls back to what was there before the nickname.
        let removed = try await send("", at: 2001)
        XCTAssertEqual(removed, .applied(.accountStateApplied))
        XCTAssertNil(try Self.stored(account.phone, aci: bob).0)
        XCTAssertNotEqual(try Self.title(account.phone, chat: account.phoneChat), "Mars")
        // … and an older set after the removal cannot resurrect it.
        let resurrect = try await send("Mars", at: 2000)
        XCTAssertEqual(resurrect, .applied(.ignored))
        XCTAssertNil(try Self.stored(account.phone, aci: bob).0)
    }

    // MARK: AC6

    func testTheNicknameNeverReachesTheLogs() async throws {
        let account = try await AccountStateFixture.account(in: XCTUnwrap(directory))
        let phone = account.phone
        let publisher = AccountStatePublisher(sender: phone.sender, store: AccountStateStore(database: phone.database))
        await publisher.publishPending()
        let secret = "Qz7 Mars Sentinel"
        let peers = PeerProfileStore(database: phone.database)
        let capture = try ProcessLogCapture()

        let envelopes = try await AccountStateFixture.phoneEmits(account) {
            try peers.setNickname(
                conversationID: account.phoneChat, nickname: XCTUnwrap(ContactNickname(secret)), now: 3000
            )
            await publisher.publishPending()
            try peers.setNickname(conversationID: account.phoneChat, nickname: nil, now: 4000)
            await publisher.publishPending()
        }
        for envelope in envelopes {
            _ = try await account.peer.processor.process(envelope)
        }
        let captured = try await capture.finish()

        XCTAssertEqual(envelopes.count, 2, "the save and the removal")
        XCTAssertFalse(captured.all.contains(secret), "the logs carry the nickname")
        XCTAssertFalse(captured.all.contains(Data(secret.utf8).base64EncodedString()), "the logs carry it, base64")
        for request in phone.server.requests(phone.putMessages(to: phone.aci)) {
            let body = try XCTUnwrap(request.httpBody)
            XCTAssertNil(body.range(of: Data(secret.utf8)), "the relay body carries the nickname in plaintext")
        }
        XCTAssertNil(try Self.stored(account.peer, aci: account.bob.aci).0, "the removal never reached the peer")
    }
}
