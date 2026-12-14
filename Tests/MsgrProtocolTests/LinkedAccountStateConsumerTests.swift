import Foundation
import GRDB
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-32.4-IOS AC1 / AC2, phone -> linked iPad: every document of `Tests/Fixtures/linked-account-state-vectors.json`
/// (MSGR-7.5-IOS's producer bytes, literally) is encrypted by the phone's production fan-out, decrypted by the iPad's
/// production `EnvelopeProcessor` (device id 2) and applied into its encrypted store, in FILE ORDER. The conflict
/// vector
/// resolves to the documented winner in both arrival orders.
final class LinkedAccountStateConsumerTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testTheVectorFileHasExactlyTheThirteenNamedDocuments() throws {
        XCTAssertEqual(try LinkedIPad.vectors().map(\.name), [
            "sentSync text (MSGR-7.3-IOS, unchanged)", "sentSync reaction", "sentSync edit", "sentSync pin",
            "sentSync timer stop", "readSync read", "readSync delivery", "deleteSync", "blockSync", "folderSync",
            "privacySync", "nicknameSync set (MSGR-18.5-IOS)", "nicknameSync remove (MSGR-18.5-IOS)",
        ], "a vector was added or lost: extend this suite with its category")
    }

    private static let sentAt: Int64 = 1_800_000_000_001

    /// The store effect of the vector's message-level documents on the iPad; false when `name` is not one of them.
    private func assertMessageEffect(
        _ name: String,
        _ account: LinkedAccount,
        _ probe: AccountStateFixture.Probe
    ) throws -> Bool {
        let ipad = account.peer
        switch name {
        case "sentSync text (MSGR-7.3-IOS, unchanged)":
            // AC1: the phone's sent message is in the iPad chat as sent BY ME.
            XCTAssertEqual(try LinkedIPad.row(ipad, timestamp: Self.sentAt), ["outgoing:sent:hi:0"])
        case "sentSync reaction":
            XCTAssertEqual(probe.ownReactions, ["\(LinkedIPad.bobText):👍"])
        case "sentSync edit":
            XCTAssertEqual(try LinkedIPad.row(ipad, timestamp: Self.sentAt), ["outgoing:sent:fixed:1"])
        case "sentSync pin":
            XCTAssertEqual(probe.pinned, 1)
        case "sentSync timer stop":
            // An explicit STOP is a recorded Off (a version row), distinct from a timer merely expiring.
            XCTAssertNil(probe.timer)
            let key = AccountStateVersions.timerKey(conversationID: account.peerChat)
            let recorded = try AccountStateFixture.query(ipad) { db in
                try Int64.fetchOne(
                    db,
                    sql: "SELECT timestamp FROM account_state_versions WHERE key = ?",
                    arguments: [key]
                )
            }
            XCTAssertEqual(recorded, 1_800_000_000_400)
        case "readSync read":
            let row = try LinkedIPad.row(ipad, timestamp: LinkedIPad.bobText)
            XCTAssertEqual(row, ["incoming:read:vector hello:0"])
            XCTAssertEqual(probe.unread, 1, "only the vector's message was read; the seeded one stays unread")
        case "readSync delivery":
            let row = try LinkedIPad.row(ipad, timestamp: LinkedIPad.bobText)
            XCTAssertEqual(row, ["incoming:read:vector hello:0"], "a delivery regressed a read message")
        default:
            return false
        }
        return true
    }

    /// The store effect of the vector's account-wide documents on the iPad.
    private func assertAccountEffect(
        _ name: String,
        _ ipad: MessagingParty,
        _ probe: AccountStateFixture.Probe
    ) throws {
        switch name {
        case "deleteSync":
            XCTAssertEqual(try LinkedIPad.row(ipad, timestamp: Self.sentAt), [], "the own message survived deleteSync")
            XCTAssertEqual(probe.pinned, 0, "the deleted message's pin survived")
        case "blockSync":
            XCTAssertTrue(probe.blocked)
        case "folderSync":
            XCTAssertEqual(probe.folders, ["11111111-2222-4333-8444-555555555555:Work:0:\(LinkedIPad.bobAci)"])
        case "privacySync":
            XCTAssertEqual(probe.privacy, [false, true, false])
            XCTAssertEqual(probe.defaultTimer, 3600)
        case "nicknameSync set (MSGR-18.5-IOS)":
            XCTAssertEqual(probe.nicknames.map(\.nickname), ["Mars"])
        default:
            XCTAssertEqual(probe.nicknames.map { $0.nickname ?? "" }, [""], "the nickname was not removed")
        }
    }

    func testEveryVectorFromThePhoneAppliesOnTheIPadInFileOrder() async throws {
        let account = try await LinkedIPad.account(in: XCTUnwrap(directory))
        let ipad = account.peer
        let vectors = try LinkedIPad.vectors()
        XCTAssertEqual(try LinkedIPad.row(ipad, timestamp: Self.sentAt), [], "the sent message was already there")

        for vector in vectors {
            let envelope = try await LinkedIPad.phoneSends(vector.json, in: account)
            let outcome = try await ipad.processor.process(envelope)
            // A delivery after a read is a valid no-op: status never goes backwards.
            if vector.name != "readSync delivery" {
                XCTAssertNotEqual(outcome, .applied(.ignored), "\(vector.name) was not applied")
            }
            let probe = try AccountStateFixture.probe(ipad, bob: LinkedIPad.bobAci)
            if try !assertMessageEffect(vector.name, account, probe) {
                try assertAccountEffect(vector.name, ipad, probe)
            }
        }
        XCTAssertEqual(
            try ipad.batches(to: LinkedIPad.bobAci).count,
            0,
            "applying the phone's changes sent Bob something"
        )
    }

    func testTheEqualTimestampReactionResolvesToTheDocumentedWinnerInBothArrivalOrders() async throws {
        let conflict = try LinkedIPad.conflict()
        let winner = conflict.winner == "a" ? conflict.a : conflict.b
        XCTAssertTrue(winner.contains("👍"), "the vector's winner is the thumbs up")
        for order in [[conflict.a, conflict.b], [conflict.b, conflict.a]] {
            let root = try XCTUnwrap(directory).appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let account = try await LinkedIPad.account(in: root)
            for json in order {
                let envelope = try await LinkedIPad.phoneSends(json, in: account)
                _ = try await account.peer.processor.process(envelope)
            }
            XCTAssertEqual(
                try AccountStateFixture.probe(account.peer, bob: LinkedIPad.bobAci).ownReactions,
                ["\(LinkedIPad.bobText):👍"]
            )
        }
    }

    func testAReplayUnderANewGuidAndTheSameBytesInACiphertextEnvelopeChangeNothing() async throws {
        let account = try await LinkedIPad.account(in: XCTUnwrap(directory))
        let ipad = account.peer
        let reaction = try XCTUnwrap(LinkedIPad.vectors().first { $0.name == "sentSync reaction" }).json
        let first = try await LinkedIPad.phoneSends(reaction, in: account)
        _ = try await ipad.processor.process(first)
        let applied = try AccountStateFixture.probe(ipad, bob: LinkedIPad.bobAci)
        let rows = try AccountStateFixture.stateRows(ipad)

        let replay = try await LinkedIPad.phoneSends(reaction, in: account)
        let replayed = try await ipad.processor.process(replay)
        XCTAssertEqual(replayed, .applied(.ignored), "a replay applied twice")

        // The same bytes outside a `sync` envelope are only an Unsupported row (not applied).
        let edit = try XCTUnwrap(LinkedIPad.vectors().first { $0.name == "sentSync pin" }).json
        let outside = try await LinkedIPad.phoneSends(edit, in: account, envelopeType: nil)
        XCTAssertNotEqual(outside.type, "sync")
        let outcome = try await ipad.processor.process(outside)
        guard case .applied(.storedUnsupported) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(try AccountStateFixture.probe(ipad, bob: LinkedIPad.bobAci).pinned, 0)
        XCTAssertEqual(try AccountStateFixture.probe(ipad, bob: LinkedIPad.bobAci).ownReactions, applied.ownReactions)
        XCTAssertEqual(try AccountStateFixture.stateRows(ipad), rows + 1, "only the Unsupported row was added")
    }
}
