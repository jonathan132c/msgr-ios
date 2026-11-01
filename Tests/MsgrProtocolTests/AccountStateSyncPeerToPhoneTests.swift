import Foundation
import GRDB
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-7.5-IOS AC1, controlled linked peer → phone: the peer (standing in for MSGR-12.11-DESKTOP) sends every named
/// state type (`AccountStateRows.peer`) as the published documents, encrypted over its real session with the phone in
/// its own account's `sync` envelope; the phone's production EnvelopeProcessor applies each into its encrypted stores.
/// Every row is then delivered again (same guid: `.duplicate`), REPLAYED (the same document re-encrypted under a new
/// guid: recorded, no second change) and, for the last-writer-wins kinds, raced by an OLDER conflicting change
/// (recorded, the newer one stands) — each converging exactly once. Offline catch-up and the phone's own concurrent
/// changes for every kind: AccountStateSyncPeerMatrixTests.
final class AccountStateSyncPeerToPhoneTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testEveryNamedStateTypeFromTheLinkedPeerAppliesOnThePhoneExactlyOnce() async throws {
        let account = try await AccountStateFixture.account(in: XCTUnwrap(directory))
        let phone = account.phone
        let bob = account.bob.aci
        let rows = try await AccountStateRows.peer(account)

        for row in rows {
            let before = try AccountStateFixture.probe(phone, bob: bob)
            XCTAssertFalse(row.holds(before), "\(row.name) already held before it was sent: the row pins nothing")
            let envelope = try await AccountStateFixture.peerSends(row.document, timestamp: row.timestamp, in: account)

            let outcome = try await phone.processor.process(envelope)

            XCTAssertNotEqual(outcome, .applied(.ignored), "\(row.name) was not applied")
            let applied = try AccountStateFixture.probe(phone, bob: bob)
            XCTAssertTrue(row.holds(applied), "\(row.name): \(applied)")
            let rowsAfter = try AccountStateFixture.stateRows(phone)
            let duplicate = try await phone.processor.process(envelope)
            XCTAssertEqual(duplicate, .duplicate, row.name)
            let replay = try await AccountStateFixture.peerSends(row.document, timestamp: row.timestamp, in: account)
            let replayed = try await phone.processor.process(replay)
            XCTAssertEqual(replayed, .applied(.ignored), "\(row.name): a replayed change applied again")
            if let older = row.older {
                let stale = try await AccountStateFixture.peerSends(older, timestamp: row.timestamp, in: account)
                let lost = try await phone.processor.process(stale)
                XCTAssertEqual(lost, .applied(.ignored), "\(row.name): an older conflicting change won")
            }
            XCTAssertEqual(try AccountStateFixture.probe(phone, bob: bob), applied, "\(row.name) changed again")
            XCTAssertEqual(try AccountStateFixture.stateRows(phone), rowsAfter, "\(row.name) wrote another row")
        }
        XCTAssertTrue(
            try phone.batches(to: bob).count == 2,
            "applying the peer's changes sent Bob something (a receipt, a reaction) — only the two seeded texts went"
        )
    }

    func testTheSameChangeFromThePeerAndThePhoneConcurrentlyResolvesByTheOrderingRule() async throws {
        let account = try await AccountStateFixture.account(in: XCTUnwrap(directory))
        let phone = account.phone
        // The phone reacts locally now; the peer's concurrent reaction to the same message is stamped EARLIER.
        try await phone.sender.sendReaction(
            conversationID: account.phoneChat, messageID: account.phoneIncoming, emoji: "❤️", remove: false
        )
        let target = ContentDocument.Target(timestamp: LinkedAccount.bobTimestamp, authorAci: account.bob.aci)
        let earlier = Int64(Date().timeIntervalSince1970 * 1000) - 60000
        let losing = ContentDocument.sentSync(
            destinationAci: account.bob.aci,
            timestamp: earlier,
            content: .reaction(timestamp: earlier, target: target, emoji: "👎", remove: false)
        )

        let outcome = try await phone.processor.process(
            AccountStateFixture.peerSends(losing, timestamp: earlier, in: account)
        )

        XCTAssertEqual(outcome, .applied(.ignored))
        XCTAssertEqual(
            try AccountStateFixture.probe(phone, bob: account.bob.aci).ownReactions,
            ["\(LinkedAccount.bobTimestamp):❤️"],
            "an older change from the peer undid the phone's newer one"
        )
    }
}
