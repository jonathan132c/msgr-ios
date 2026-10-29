import Foundation
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-7.4-IOS AC2 / AC4: the retained producer bytes MSGR-12.7-DESKTOP implements against. The committed fixture
/// `Tests/Fixtures/linked-initial-state-vector.json` holds the canonical snapshot the PRODUCTION encoder makes of the
/// seeded stores and the exact chunk documents for it; the published schema `contracts/schemas/linked-initial-state-
/// v1.json` (the contract record's `spec.path`) must accept those bytes and be closed, and the contract record's wire
/// names must be the encoder's. A `mock` checker validates none of this by itself; these tests do.
final class LinkedStateSnapshotVectorTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private static func json(_ path: String) throws -> [String: Any] {
        let data = try Data(contentsOf: root.appendingPathComponent(path))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any], path)
    }

    private static func vector() throws -> [String: Any] {
        try json("Tests/Fixtures/linked-initial-state-vector.json")
    }

    func testTheProductionEncoderReproducesTheCommittedSnapshotBytes() throws {
        let vector = try Self.vector()
        let ownAci = try XCTUnwrap(vector["ownAci"] as? String)
        let party = try ProtocolFixture.party(name: "phone", in: XCTUnwrap(directory))
        try LinkedStateFixture.seed(party.database, ownAci: ownAci)

        let produced = try LinkedStateSnapshot(LinkedStateInventoryStore(database: party.database).read()).encoded()

        let committed = try XCTUnwrap(vector["snapshot"] as? String)
        XCTAssertEqual(String(bytes: produced, encoding: .utf8), committed)
        XCTAssertEqual(
            try LinkedStateSnapshot.decode(Data(committed.utf8)),
            LinkedStateFixture.expected(ownAci: ownAci)
        )
    }

    func testTheCommittedChunkDocumentsAreTheProducersChunksOfThoseBytes() throws {
        let vector = try Self.vector()
        let snapshot = try Data(XCTUnwrap(vector["snapshot"] as? String).utf8)
        let snapshotId = try XCTUnwrap(vector["snapshotId"] as? String)
        let timestamp = try XCTUnwrap(vector["timestamp"] as? Int64)
        let committed = try XCTUnwrap(vector["chunks"] as? [String])

        let chunks = try XCTUnwrap(ContentDocument.snapshotChunks(
            of: snapshot,
            snapshotId: snapshotId,
            timestamp: timestamp
        ))

        XCTAssertEqual(
            chunks.map { String(bytes: ContentDocument.snapshotChunk($0).encoded(), encoding: .utf8) },
            committed
        )
        for document in committed {
            guard case let .snapshotChunk(chunk) = ContentDocument.decode(Data(document.utf8)) else {
                return XCTFail("a committed chunk does not decode")
            }
            XCTAssertEqual(String(bytes: ContentDocument.snapshotChunk(chunk).encoded(), encoding: .utf8), document)
        }
        XCTAssertEqual(
            committed.map { ContentPadding.pad(Data($0.utf8)).count },
            try XCTUnwrap(vector["paddedChunkLengths"] as? [Int])
        )
        XCTAssertEqual(vector["filler"] as? String, String(bytes: MessageSender.snapshotFiller, encoding: .utf8))
        XCTAssertEqual(
            vector["request"] as? String,
            String(bytes: ContentDocument.snapshotRequest(timestamp: timestamp).encoded(), encoding: .utf8)
        )
    }

    func testChunksAreConsecutiveBoundedRangesAndOversizeIsRefused() throws {
        let id = "5b1e2c3d-4f5a-4b6c-8d7e-9f0a1b2c3d4e"
        let size = ContentDocument.SnapshotChunk.maxDataBytes
        let bytes = Data((0 ..< (2 * size + 7)).map { UInt8($0 % 251) })

        let chunks = try XCTUnwrap(ContentDocument.snapshotChunks(of: bytes, snapshotId: id, timestamp: 3))

        XCTAssertEqual(chunks.map(\.index), [0, 1, 2])
        XCTAssertEqual(chunks.map(\.total), [3, 3, 3])
        XCTAssertEqual(chunks.map(\.data.count), [size, size, 7])
        XCTAssertEqual(chunks.reduce(Data()) { $0 + $1.data }, bytes)
        let tooLarge = Data(count: size * ContentDocument.SnapshotChunk.maxChunks + 1)
        XCTAssertNil(ContentDocument.snapshotChunks(of: tooLarge, snapshotId: id, timestamp: 3))
        XCTAssertNil(ContentDocument.snapshotChunks(of: Data(), snapshotId: id, timestamp: 3))
        XCTAssertNil(ContentDocument.snapshotChunks(of: bytes, snapshotId: id.uppercased(), timestamp: 3))
    }

    // MARK: - The published schema and contract record

    func testThePublishedSchemaAcceptsTheCommittedBytesAndIsClosed() throws {
        let schema = try Self.json("contracts/schemas/linked-initial-state-v1.json")
        let definitions = try XCTUnwrap(schema["$defs"] as? [String: Any])
        let snapshot = try JSONSerialization
            .jsonObject(with: Data(XCTUnwrap(Self.vector()["snapshot"] as? String).utf8))
        XCTAssertEqual(SchemaCheck(definitions: definitions).problems(snapshot, against: schema), [])
        let chunk = try XCTUnwrap(definitions["snapshotChunk"])
        for document in try XCTUnwrap(Self.vector()["chunks"] as? [String]) {
            let value = try JSONSerialization.jsonObject(with: Data(document.utf8))
            XCTAssertEqual(SchemaCheck(definitions: definitions).problems(value, against: chunk), [])
        }
        let request = try JSONSerialization.jsonObject(with: Data(XCTUnwrap(Self.vector()["request"] as? String).utf8))
        XCTAssertEqual(
            try SchemaCheck(definitions: definitions).problems(
                request,
                against: XCTUnwrap(definitions["snapshotRequest"])
            ),
            []
        )
        // Red-capable: an extra field (e.g. a recovery key) and a missing required one are both refused.
        var forged = try XCTUnwrap(snapshot as? [String: Any])
        var settings = try XCTUnwrap(forged["settings"] as? [String: Any])
        settings["recoveryKey"] = "abcd"
        settings.removeValue(forKey: "readReceipts")
        forged["settings"] = settings
        XCTAssertEqual(
            SchemaCheck(definitions: definitions).problems(forged, against: schema).sorted(),
            ["settings: missing readReceipts", "settings: unexpected recoveryKey"]
        )
    }

    func testTheContractRecordResolvesItsSchemaAndNamesOnlyEncoderKeys() throws {
        let record = try String(
            contentsOf: Self.root.appendingPathComponent("contracts/msgr-7-4-ios.yaml"),
            encoding: .utf8
        )
        XCTAssertTrue(record.contains("path: schemas/linked-initial-state-v1.json"))
        XCTAssertTrue(record.contains("name: msgr-linked-initial-state-v1"))
        XCTAssertTrue(record.contains("type: mock"))
        XCTAssertFalse(record.contains("dependsOn:"), "no contract dependency is assigned to this ticket")
        let vector = try Self.vector()
        let documents = try [XCTUnwrap(vector["snapshot"] as? String), XCTUnwrap(vector["request"] as? String)]
            + XCTUnwrap(vector["chunks"] as? [String])
        let encoded = documents.joined()
        let names = record.split(separator: "\n").compactMap { line -> String? in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("name: "), !trimmed.hasPrefix("name: msgr-") else { return nil }
            return String(trimmed.dropFirst("name: ".count))
        }
        XCTAssertGreaterThan(names.count, 30)
        for name in names {
            XCTAssertTrue(
                encoded.contains("\"\(name)\":"),
                "the record names a wire key the encoder never writes: \(name)"
            )
        }
    }
}

/// A minimal JSON-Schema subset checker (type, properties, required, additionalProperties: false, items, enum, $ref
/// into `$defs`) — enough to prove the committed bytes fit the published schema and that the schema is closed.
struct SchemaCheck {
    let definitions: [String: Any]

    func problems(_ value: Any, against schema: Any, at path: String = "") -> [String] {
        guard var rule = schema as? [String: Any] else { return ["\(path): schema is not an object"] }
        let reference = (rule["$ref"] as? String)?.split(separator: "/").last.map(String.init)
        if let reference, let target = definitions[reference] as? [String: Any] {
            rule = target
        }
        if let allowed = rule["enum"] as? [String], let string = value as? String, !allowed.contains(string) {
            return ["\(path): \(string) not in enum"]
        }
        switch rule["type"] as? String {
        case "object":
            return objectProblems(value, rule, path)
        case "array":
            guard let array = value as? [Any] else { return ["\(path): not an array"] }
            return array.enumerated().flatMap { index, item in
                problems(item, against: rule["items"] ?? [:], at: "\(path)[\(index)]")
            }
        case "string":
            return value is String ? [] : ["\(path): not a string"]
        case "integer":
            return (value as? NSNumber)
                .map { CFGetTypeID($0) != CFBooleanGetTypeID() } == true ? [] : ["\(path): not an integer"]
        case "boolean":
            return (value as? NSNumber)
                .map { CFGetTypeID($0) == CFBooleanGetTypeID() } == true ? [] : ["\(path): not a boolean"]
        default:
            return ["\(path): unknown type"]
        }
    }

    private func objectProblems(_ value: Any, _ rule: [String: Any], _ path: String) -> [String] {
        guard let object = value as? [String: Any] else { return ["\(path): not an object"] }
        let properties = rule["properties"] as? [String: Any] ?? [:]
        var found: [String] = []
        if rule["additionalProperties"] as? Bool != false {
            found.append("\(path): schema is not closed")
        }
        let prefix = path.isEmpty ? "" : "\(path)."
        let label = path.isEmpty ? "root" : path
        for key in (rule["required"] as? [String] ?? []) where object[key] == nil {
            found.append("\(label): missing \(key)")
        }
        for (key, item) in object {
            guard let property = properties[key] else {
                found.append("\(label): unexpected \(key)")
                continue
            }
            found += problems(item, against: property, at: prefix + key)
        }
        return found
    }
}
