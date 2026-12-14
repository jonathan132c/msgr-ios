import Foundation
import GRDB
import MsgrAPI
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-32.4-IOS: the phone (device 1) and the linked iPad (device 2: the phone's aci and identity, its own encrypted
/// database, the production `EnvelopeProcessor` and `MessageSender` of a device id >= 2) over real LibSignalClient
/// sessions, with the vector's own acis, so `Tests/Fixtures/linked-account-state-vectors.json` applies byte for byte.
/// The iPad is `LinkedAccount.peer`; the relay never lists devices for it (`GET /v1/devices` is unrouted).
enum LinkedIPad {
    static let ownAci = "0a1b2c3d-4e5f-4a6b-8c7d-9e0f1a2b3c4d"
    static let bobAci = "6f1c2b9e-8d3a-4c57-9e21-0a4b5c6d7e8f"
    /// The timestamp of Bob's text, which the vector's read / reaction documents name.
    static let bobText: Int64 = 1_800_000_000_000

    private static let fixture = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures/linked-account-state-vectors.json")

    /// The vector file's documents, in file order, exactly as committed.
    static func vectors() throws -> [(name: String, json: String)] {
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: fixture))
        let file = try XCTUnwrap(object as? [String: Any])
        let rows = try XCTUnwrap(file["vectors"] as? [[String: String]])
        return try rows.map { try (XCTUnwrap($0["name"]), XCTUnwrap($0["json"])) }
    }

    /// The conflict vector's two documents (equal timestamps) and the winner's key.
    struct Conflict {
        let a: String
        let b: String
        let winner: String
    }

    static func conflict() throws -> Conflict {
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: fixture))
        let file = try XCTUnwrap(object as? [String: Any])
        let conflict = try XCTUnwrap(file["conflict"] as? [String: String])
        return try Conflict(
            a: XCTUnwrap(conflict["a"]),
            b: XCTUnwrap(conflict["b"]),
            winner: XCTUnwrap(conflict["winner"])
        )
    }

    /// The account under the vector's acis; Bob's text at `bobText` is held by both devices.
    static func account(in root: URL) async throws -> LinkedAccount {
        let account = try await AccountStateFixture.account(in: root, ownAci: ownAci, bobAci: bobAci)
        for device in [account.phone, account.peer] {
            try device.messages.apply(
                .text(timestamp: bobText, body: "vector hello", quote: nil),
                guid: UUID().uuidString.lowercased(), sourceAci: bobAci, sourceDeviceId: 1, receivedAt: 3
            )
        }
        return account
    }

    /// The phone sends `json` (the vector's literal bytes) to the iPad: its production fan-out, envelope type `sync`;
    /// returns the envelope the relay delivers to device 2.
    static func phoneSends(
        _ json: String,
        in account: LinkedAccount,
        envelopeType: String? = "sync"
    ) async throws -> IncomingEnvelope {
        let timestamp = Int64(Date().timeIntervalSince1970 * 1000)
        _ = try await account.phone.sender.submitSync(
            encoded: Data(json.utf8), timestamp: timestamp, envelopeType: envelopeType
        )
        let batch = try XCTUnwrap(account.phone.batches(to: account.phone.aci).last)
        return try MessagingFixture.envelope(batch, from: account.phone, toDevice: 2)
    }

    /// The text of every row of `sql` on `party`'s database.
    static func strings(_ party: MessagingParty, _ sql: String) throws -> [String] {
        try AccountStateFixture.query(party) { db in try String.fetchAll(db, sql: sql) }
    }

    /// The iPad's message row with content timestamp `timestamp`, as `direction:status:body:edited`.
    static func row(_ party: MessagingParty, timestamp: Int64) throws -> [String] {
        try strings(
            party,
            """
            SELECT direction || ':' || COALESCE(status, 'none') || ':' || COALESCE(body, '') || ':' ||
                   (edited_at IS NOT NULL) FROM messages WHERE timestamp = \(timestamp)
            """
        )
    }
}
