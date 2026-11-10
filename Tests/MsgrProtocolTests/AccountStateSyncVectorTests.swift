import Foundation
@testable import MsgrProtocol
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-7.5-IOS AC3 / AC4: the retained producer bytes MSGR-12.11-DESKTOP implements against. Every document in
/// `Tests/Fixtures/linked-account-state-vectors.json` is exactly what the PRODUCTION encoder writes for the document
/// built here, decodes back to it, fits the published schema `contracts/schemas/linked-account-state-v1.json` (closed),
/// and the contract record's wire names are the encoder's. A `mock` checker validates none of this by itself.
final class AccountStateSyncVectorTests: XCTestCase {
    private static let own = "0a1b2c3d-4e5f-4a6b-8c7d-9e0f1a2b3c4d"
    private static let peer = "6f1c2b9e-8d3a-4c57-9e21-0a4b5c6d7e8f"
    private static let folderID = "11111111-2222-4333-8444-555555555555"

    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private static func json(_ path: String) throws -> [String: Any] {
        let data = try Data(contentsOf: root.appendingPathComponent(path))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any], path)
    }

    private static func vectors() throws -> [(name: String, json: String)] {
        let file = try json("Tests/Fixtures/linked-account-state-vectors.json")
        let rows = try XCTUnwrap(file["vectors"] as? [[String: String]])
        return try rows.map { row in try (XCTUnwrap(row["name"]), XCTUnwrap(row["json"])) }
    }

    /// The document each committed vector must be, built through the production types; and the schema def it fits.
    private static let expected: [String: (document: ContentDocument, definition: String)] = {
        let peerMessage = ContentDocument.Target(timestamp: 1_800_000_000_000, authorAci: peer)
        let ownMessage = ContentDocument.Target(timestamp: 1_800_000_000_001, authorAci: own)
        func sent(_ timestamp: Int64, _ content: ContentDocument) -> ContentDocument {
            .sentSync(destinationAci: peer, timestamp: timestamp, content: content)
        }
        return [
            "sentSync text (MSGR-7.3-IOS, unchanged)": (
                sent(1_800_000_000_001, .text(timestamp: 1_800_000_000_001, body: "hi", quote: nil)), "sentSyncText"
            ),
            "sentSync reaction": (
                sent(
                    1_800_000_000_100,
                    .reaction(timestamp: 1_800_000_000_100, target: peerMessage, emoji: "👍", remove: false)
                ),
                "sentSyncReaction"
            ),
            "sentSync edit": (
                sent(
                    1_800_000_000_200,
                    .edit(timestamp: 1_800_000_000_200, targetTimestamp: 1_800_000_000_001, body: "fixed")
                ),
                "sentSyncEdit"
            ),
            "sentSync pin": (
                sent(1_800_000_000_300, .pin(timestamp: 1_800_000_000_300, target: ownMessage, unpin: false)),
                "sentSyncPin"
            ),
            "sentSync timer stop": (
                sent(1_800_000_000_400, .timerUpdate(timestamp: 1_800_000_000_400, expireTimerSeconds: 0)),
                "sentSyncTimerUpdate"
            ),
            "readSync read": (
                .accountState(.readSync(
                    timestamp: 1_800_000_000_500, type: .read, authorAci: peer, timestamps: [1_800_000_000_000]
                )),
                "readSync"
            ),
            "readSync delivery": (
                .accountState(.readSync(
                    timestamp: 1_800_000_000_510, type: .delivery, authorAci: peer, timestamps: [1_800_000_000_000]
                )),
                "readSync"
            ),
            "deleteSync": (.accountState(.deleteSync(timestamp: 1_800_000_000_600, target: ownMessage)), "deleteSync"),
            "blockSync": (
                .accountState(.blockSync(timestamp: 1_800_000_000_700, peerAci: peer, blocked: true)), "blockSync"
            ),
            "folderSync": (
                .accountState(.folderSync(
                    timestamp: 1_800_000_000_800,
                    folders: [SyncedFolder(id: folderID, name: "Work", memberAcis: [peer], memberGroupIds: ["grp-1"])]
                )),
                "folderSync"
            ),
            "privacySync": (
                .accountState(.privacySync(
                    timestamp: 1_800_000_000_900,
                    privacy: SyncedPrivacy(
                        readReceipts: false, typingIndicators: true, linkPreviews: false, defaultTimerSeconds: 3600
                    )
                )),
                "privacySync"
            ),
            // MSGR-18.5-IOS: the ticket's two vectors, verbatim (key order v, kind, timestamp, peerAci, nickname).
            "nicknameSync set (MSGR-18.5-IOS)": (
                .accountState(.nicknameSync(
                    timestamp: 1_767_225_600_000, peerAci: "0f8c2a4e-6b1d-4f3a-9c7e-2d5b8a1e4f60", nickname: "Mars"
                )),
                "nicknameSync"
            ),
            "nicknameSync remove (MSGR-18.5-IOS)": (
                .accountState(.nicknameSync(
                    timestamp: 1_767_225_660_000, peerAci: "0f8c2a4e-6b1d-4f3a-9c7e-2d5b8a1e4f60", nickname: ""
                )),
                "nicknameSync"
            ),
        ]
    }()

    func testEveryCommittedVectorIsTheProductionEncodersBytes() throws {
        let vectors = try Self.vectors()
        XCTAssertEqual(vectors.count, Self.expected.count, "a vector was added or lost without its document")
        for vector in vectors {
            let expected = try XCTUnwrap(Self.expected[vector.name], vector.name).document
            XCTAssertEqual(
                String(bytes: expected.encoded(), encoding: .utf8),
                vector.json,
                "\(vector.name): the production encoder writes other bytes"
            )
            XCTAssertEqual(ContentDocument.decode(Data(vector.json.utf8)), expected, vector.name)
        }
    }

    func testEveryKindOfTheClosedInventoryHasAVector() throws {
        let kinds = try Set(Self.vectors().map { vector -> String in
            let object = try JSONSerialization.jsonObject(with: Data(vector.json.utf8)) as? [String: Any]
            let kind = object?["kind"] as? String ?? ""
            let nested = (object?["content"] as? [String: Any])?["kind"] as? String
            return nested.map { "\(kind).\($0)" } ?? kind
        })
        XCTAssertEqual(kinds, [
            "sentSync.text", "sentSync.reaction", "sentSync.edit", "sentSync.pin", "sentSync.timerUpdate",
            "readSync", "deleteSync", "blockSync", "folderSync", "privacySync", "nicknameSync",
        ])
        XCTAssertEqual(ContentDocument.accountStateKinds, [
            "readSync", "deleteSync", "blockSync", "folderSync", "privacySync", "nicknameSync",
        ])
    }

    func testThePublishedSchemaAcceptsEveryVectorAndIsClosed() throws {
        let schema = try Self.json("contracts/schemas/linked-account-state-v1.json")
        let definitions = try XCTUnwrap(schema["$defs"] as? [String: Any])
        let check = SchemaCheck(definitions: definitions)
        for vector in try Self.vectors() {
            let name = try XCTUnwrap(Self.expected[vector.name]).definition
            let value = try JSONSerialization.jsonObject(with: Data(vector.json.utf8))
            let definition = try XCTUnwrap(definitions[name], name)
            XCTAssertEqual(check.problems(value, against: definition), [], vector.name)
        }
        // Red-capable: an extra field (a recovery key, an appearance setting) and a missing required one are refused.
        let privacy = try XCTUnwrap(Self.vectors().first { $0.name == "privacySync" })
        var forged = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(privacy.json.utf8)) as? [String: Any])
        forged["recoveryKey"] = "abcd"
        forged["appearance"] = "dark"
        forged.removeValue(forKey: "readReceipts")
        XCTAssertEqual(
            try check.problems(forged, against: XCTUnwrap(definitions["privacySync"])).sorted(),
            ["root: missing readReceipts", "root: unexpected appearance", "root: unexpected recoveryKey"]
        )
    }

    func testTheConflictVectorResolvesToTheDocumentedWinnerInEitherOrder() throws {
        let file = try Self.json("Tests/Fixtures/linked-account-state-vectors.json")
        let conflict = try XCTUnwrap(file["conflict"] as? [String: String])
        let first = try XCTUnwrap(conflict["a"])
        let second = try XCTUnwrap(conflict["b"])
        XCTAssertEqual(conflict["winner"], "b")
        let directory = try ProtocolFixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        var finals: [[String]] = []
        for (index, order) in [[first, second], [second, first]].enumerated() {
            let root = directory.appendingPathComponent("order-\(index)", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let database = try MsgrDatabase.open(
                at: root.appendingPathComponent(MsgrDatabase.fileName),
                keychain: InMemoryKeychain()
            )
            defer { try? database.close() }
            let messages = MessageStore(database: database)
            _ = try ConversationStore(database: database).openOrCreateDirectConversation(aci: Self.peer)
            try messages.apply(
                .text(timestamp: 1_800_000_000_000, body: "x", quote: nil),
                guid: UUID().uuidString, sourceAci: Self.peer, sourceDeviceId: 1, receivedAt: 1
            )
            for json in order {
                let document = ContentDocument.decode(Data(json.utf8))
                let content = try XCTUnwrap(EnvelopeProcessor.accountStateContent(document))
                try messages.apply(
                    content, guid: UUID().uuidString, sourceAci: Self.own, sourceDeviceId: 2, receivedAt: 2
                )
            }
            try finals.append(database.queue.read { db in try String.fetchAll(db, sql: "SELECT emoji FROM reactions") })
        }
        XCTAssertEqual(finals, [["👍"], ["👍"]])
    }

    func testMalformedAccountStateDocumentsAreUnsupported() {
        let malformed = [
            #"{"v":1,"kind":"readSync","timestamp":5,"type":"read","targetAuthorAci":"\#(Self.peer)","timestamps":[]}"#,
            #"{"v":1,"kind":"readSync","timestamp":5,"type":"seen","targetAuthorAci":"\#(Self.peer)","#
                + #""timestamps":[1]}"#,
            #"{"v":1,"kind":"deleteSync","timestamp":5,"targetAuthorAci":"\#(Self.peer.uppercased())","#
                + #""targetTimestamp":1}"#,
            #"{"v":1,"kind":"blockSync","timestamp":5,"peerAci":"not-an-aci","blocked":true}"#,
            #"{"v":1,"kind":"blockSync","timestamp":5,"peerAci":"\#(Self.peer)"}"#,
            #"{"v":1,"kind":"folderSync","timestamp":5,"folders":[{"id":"\#(Self.folderID)","name":" Work","#
                + #""memberAcis":[],"memberGroupIds":[]}]}"#,
            #"{"v":1,"kind":"privacySync","timestamp":5,"readReceipts":true,"typingIndicators":true,"#
                + #""linkPreviews":true,"defaultTimerSeconds":-1}"#,
            #"{"v":1,"kind":"privacySync","timestamp":5,"readReceipts":true,"typingIndicators":true}"#,
        ]
        for json in malformed {
            XCTAssertEqual(ContentDocument.decode(Data(json.utf8)), .unsupported(timestamp: 5), json)
        }
    }

    func testTheContractRecordResolvesItsSchemaAndNamesOnlyEncoderKeys() throws {
        let record = try String(
            contentsOf: Self.root.appendingPathComponent("contracts/msgr-7-5-ios.yaml"),
            encoding: .utf8
        )
        XCTAssertTrue(record.contains("path: schemas/linked-account-state-v1.json"))
        XCTAssertTrue(record.contains("name: msgr-linked-account-state-v1"))
        XCTAssertTrue(record.contains("type: mock"))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: Self.root.appendingPathComponent("contracts/schemas/linked-account-state-v1.json").path
        ))
        XCTAssertFalse(record.contains("dependsOn:"), "no contract dependency is assigned to this ticket")
        let encoded = try Self.vectors().map(\.json).joined()
        let names = record.split(separator: "\n").compactMap { line -> String? in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("name: "), !trimmed.hasPrefix("name: msgr-") else { return nil }
            return String(trimmed.dropFirst("name: ".count))
        }
        XCTAssertGreaterThan(names.count, 20)
        for name in names {
            XCTAssertTrue(
                encoded.contains("\"\(name)\":"),
                "the record names a wire key the encoder never writes: \(name)"
            )
        }
    }
}
