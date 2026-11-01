import Foundation
import GRDB
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-7.5-IOS AC1, phone → controlled linked peer: every named state type is changed through the phone's PRODUCTION
/// mutation path (MessageSender, ReadReceiptCoordinator, ConversationRequestActions, the local store + the
/// AccountStatePublisher; `AccountStateRows.phone`), leaves as real LibSignalClient ciphertext in the `sync` batch, and
/// is applied by the peer's real EnvelopeProcessor into its own encrypted stores — after which the two devices' account
/// state is identical. Each row also redelivers its envelopes (the same guids): a duplicate never applies twice.
/// Replays under a new guid, older conflicting changes and offline catch-up: AccountStateSyncMatrixTests.
final class AccountStateSyncRoundTripTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testEveryNamedStateTypeChangedOnThePhoneConvergesOnTheLinkedPeerExactlyOnce() async throws {
        let root = try XCTUnwrap(directory)
        let account = try await AccountStateFixture.account(in: root)
        let phone = account.phone
        let inventory = try await AccountStateRows.phone(account, root: root)
        XCTAssertEqual(inventory.baseline, 0)

        for row in inventory.rows {
            let before = try AccountStateFixture.probe(account.peer, bob: account.bob.aci)
            let envelopes = try await AccountStateFixture.phoneEmits(account) { try await row.act(account) }
            XCTAssertFalse(envelopes.isEmpty, "\(row.name): the phone sent its other device nothing")
            for envelope in envelopes {
                let outcome = try await account.peer.processor.process(envelope)
                XCTAssertNotEqual(outcome, .applied(.ignored), "\(row.name): the peer did not apply it")
            }
            let phoneState = try AccountStateFixture.probe(phone, bob: account.bob.aci)
            let peerState = try AccountStateFixture.probe(account.peer, bob: account.bob.aci)
            XCTAssertNotEqual(peerState, before, "\(row.name): nothing changed on the peer")
            XCTAssertEqual(peerState, phoneState, "\(row.name): the devices diverged")
            for envelope in envelopes {
                let replay = try await account.peer.processor.process(envelope)
                XCTAssertEqual(replay, .duplicate, "\(row.name): a redelivered envelope was processed again")
            }
            XCTAssertEqual(try AccountStateFixture.probe(account.peer, bob: account.bob.aci), peerState, row.name)
        }

        let final = try AccountStateFixture.probe(account.peer, bob: account.bob.aci)
        Self.assertPhoneInventoryEnded(final)
    }

    /// What every phone row together leaves on a device that applied all of them.
    static func assertPhoneInventoryEnded(
        _ final: AccountStateFixture.Probe,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(final.ownReactions, ["\(LinkedAccount.bobTimestamp):👍"], file: file, line: line)
        XCTAssertEqual(final.pinned, 1, file: file, line: line)
        XCTAssertNil(final.timer, "the explicit stop did not reach the peer", file: file, line: line)
        XCTAssertFalse(final.blocked, file: file, line: line)
        XCTAssertEqual(final.folders.map { $0.split(separator: ":")[1] }, ["Family", "Work"], file: file, line: line)
        XCTAssertEqual(final.privacy, [false, true, false], file: file, line: line)
        XCTAssertEqual(final.defaultTimer, 86400, file: file, line: line)
        XCTAssertEqual(
            final.outgoingBodies.map { $0.split(separator: ":", maxSplits: 1)[1] }, ["first, edited"],
            file: file, line: line
        )
        XCTAssertEqual(final.unread, 0, file: file, line: line)
        XCTAssertTrue(
            final.incomingStatuses.allSatisfy { !$0.hasSuffix(":none") }, "\(final.incomingStatuses)",
            file: file, line: line
        )
    }
}
