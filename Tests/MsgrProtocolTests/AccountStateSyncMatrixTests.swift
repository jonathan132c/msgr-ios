import Foundation
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-7.5-IOS AC1, phone → linked peer, the rest of the matrix over EVERY named state type (`AccountStateRows.phone`,
/// each made through the phone's production mutation path):
/// - REPLAYED: the phone's own fan-out re-encrypts the exact document it sent (read back by a test-only device 3), so
///   the peer sees the same change under a NEW guid — recorded, never applied twice;
/// - CONCURRENT: for the last-writer-wins kinds, an older conflicting change to the same state key arrives BEFORE the
///   phone's change (the newer one must still win) and another AFTER it (it must lose);
/// - OFFLINE: the peer is away while the phone makes every change, then catches up through its production
///   DeliveryCoordinator drain with the stale, replayed and duplicated envelopes mixed into the queue.
final class AccountStateSyncMatrixTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// The phone's fan-out sends each document again; the envelopes device 2 would get.
    private func resend(_ documents: [ContentDocument], in account: LinkedAccount) async throws -> [IncomingEnvelope] {
        var envelopes: [IncomingEnvelope] = []
        for document in documents {
            let stamp = try XCTUnwrap(AccountStateFixture.stamp(of: document), "not an account-state document")
            try await envelopes.append(AccountStateFixture.phoneResends(document, timestamp: stamp, in: account))
        }
        return envelopes
    }

    func testEveryPhoneChangeReplayedUnderANewGuidOrRacedByAnOlderChangeConvergesOnThePeerOnce() async throws {
        let root = try XCTUnwrap(directory)
        let account = try await AccountStateFixture.account(in: root, tap: true)
        let peer = account.peer
        let bob = account.bob.aci
        let inventory = try await AccountStateRows.phone(account, root: root)
        var raced = Set<String>()

        for row in inventory.rows {
            let emitted = try await AccountStateFixture.phoneEmissions(account) { try await row.act(account) }
            XCTAssertFalse(emitted.isEmpty, "\(row.name): the phone sent its other device nothing")
            let documents = emitted.map(\.document)
            // The race: an older conflicting change, sent later, reaches the peer FIRST.
            let early = try await resend(AccountStateFixture.olderConflicts(documents, margin: 2), in: account)
            for envelope in early {
                _ = try await peer.processor.process(envelope)
            }
            for emission in emitted {
                let outcome = try await peer.processor.process(emission.envelope)
                XCTAssertNotEqual(outcome, .applied(.ignored), "\(row.name): the newer change lost to an older one")
            }
            let phoneState = try AccountStateFixture.probe(account.phone, bob: bob)
            let settled = try AccountStateFixture.probe(peer, bob: bob)
            XCTAssertEqual(settled, phoneState, "\(row.name): the devices diverged")
            let rows = try AccountStateFixture.stateRows(peer)

            for emission in emitted {
                let duplicate = try await peer.processor.process(emission.envelope)
                XCTAssertEqual(duplicate, .duplicate, "\(row.name): the same guid was processed again")
            }
            for replay in try await resend(documents, in: account) {
                let replayed = try await peer.processor.process(replay)
                XCTAssertEqual(replayed, .applied(.ignored), "\(row.name): a replayed change applied again")
            }
            let late = try await resend(AccountStateFixture.olderConflicts(documents, margin: 1), in: account)
            for envelope in late {
                let lost = try await peer.processor.process(envelope)
                XCTAssertEqual(lost, .applied(.ignored), "\(row.name): an older conflicting change won")
            }
            if !early.isEmpty {
                raced.insert(row.name)
            }

            XCTAssertEqual(try AccountStateFixture.probe(peer, bob: bob), settled, "\(row.name) changed again")
            XCTAssertEqual(try AccountStateFixture.stateRows(peer), rows, "\(row.name) wrote another row")
        }

        XCTAssertEqual(raced, [
            "reaction", "edit", "pin", "disappearing timer set", "disappearing timer stop",
            "folder name / order / membership", "privacy toggles", "block", "unblock",
        ], "a last-writer-wins kind was never raced")
        try AccountStateSyncRoundTripTests.assertPhoneInventoryEnded(AccountStateFixture.probe(peer, bob: bob))
    }

    func testAnOfflinePeerDrainsEveryNamedStateTypeWithStaleReplayedAndDuplicateEnvelopesMixedIn() async throws {
        let root = try XCTUnwrap(directory)
        let account = try await AccountStateFixture.account(in: root, tap: true)
        let peer = account.peer
        let bob = account.bob.aci
        let inventory = try await AccountStateRows.phone(account, root: root)
        let before = try AccountStateFixture.probe(peer, bob: bob)

        // The peer is offline for the whole inventory: nothing reaches it while the phone changes every kind.
        var emitted: [PhoneEmission] = []
        var stale: [(early: ContentDocument, late: ContentDocument)] = []
        for row in inventory.rows {
            let sent = try await AccountStateFixture.phoneEmissions(account) { try await row.act(account) }
            XCTAssertFalse(sent.isEmpty, "\(row.name): the phone queued nothing for its other device")
            emitted += sent
            let documents = sent.map(\.document)
            stale += zip(
                AccountStateFixture.olderConflicts(documents, margin: 2),
                AccountStateFixture.olderConflicts(documents, margin: 1)
            ).map { (early: $0, late: $1) }
        }
        let early = try await resend(stale.map(\.early), in: account)
        let replays = try await resend(emitted.map(\.document), in: account)
        let late = try await resend(stale.map(\.late), in: account)
        XCTAssertGreaterThanOrEqual(early.count, 9, "the queue carries no stale change for some last-writer-wins kind")
        // Stale changes first, then the real ones, then their replays (new guids), later stale changes and a
        // redelivered duplicate (same guid) — over three pages.
        let real = emitted.map(\.envelope)
        let queue = early + real + replays + late + [real[0]]
        let third = queue.count / 3
        try peer.server.on(
            DeliveryFixture.getMessages,
            DeliveryFixture.page(Array(queue.prefix(third)), more: true),
            DeliveryFixture.page(Array(queue.dropFirst(third).prefix(third)), more: true),
            DeliveryFixture.page(Array(queue.dropFirst(2 * third)), more: false),
            DeliveryFixture.page(queue, more: false)
        )
        for envelope in queue {
            peer.server.on(DeliveryFixture.delete(envelope.guid), ProtocolFixture.accepted)
        }
        let coordinator = try DeliveryFixture.coordinator(peer)

        _ = try await coordinator.drain()

        let caughtUp = try AccountStateFixture.probe(peer, bob: bob)
        XCTAssertNotEqual(caughtUp, before)
        XCTAssertEqual(caughtUp, try AccountStateFixture.probe(account.phone, bob: bob), "the peer did not converge")
        AccountStateSyncRoundTripTests.assertPhoneInventoryEnded(caughtUp)
        XCTAssertEqual(Set(DeliveryFixture.deletedGuids(peer)), Set(queue.map(\.guid)), "every envelope was acked")
        let rows = try AccountStateFixture.stateRows(peer)

        // A crash before the acks: the whole queue again.
        _ = try await coordinator.drain()

        XCTAssertEqual(try AccountStateFixture.probe(peer, bob: bob), caughtUp)
        XCTAssertEqual(try AccountStateFixture.stateRows(peer), rows, "a redelivered change applied twice")
    }
}
