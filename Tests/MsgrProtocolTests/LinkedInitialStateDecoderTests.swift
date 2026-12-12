import Foundation
@testable import MsgrProtocol
import MsgrStorage
import XCTest

/// MSGR-32.13-IOS: the consumer's strict reader is pinned to contracts/schemas/linked-initial-state-v1.json (its key
/// sets equal the schema's at every level) and to the published vector, and refuses everything the closed schema does.
final class LinkedInitialStateDecoderTests: XCTestCase {
    private static func fixture() throws -> [String: Any] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/linked-initial-state-vector.json")
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url))
        return try XCTUnwrap(object as? [String: Any])
    }

    static func vectorSnapshot() throws -> Data {
        try Data(XCTUnwrap(fixture()["snapshot"] as? String).utf8)
    }

    private static func schema() throws -> [String: Any] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("contracts/schemas/linked-initial-state-v1.json")
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    /// The vector, edited through `change`, re-encoded.
    private func mutated(_ change: (inout [String: Any]) -> Void) throws -> Data {
        var document = try XCTUnwrap(JSONSerialization.jsonObject(with: Self.vectorSnapshot()) as? [String: Any])
        change(&document)
        return try JSONSerialization.data(withJSONObject: document)
    }

    private func assertRefused(_ bytes: Data, _ message: String, line: UInt = #line) {
        XCTAssertThrowsError(try LinkedInitialStateDecoder.decode(bytes), message, line: line) { error in
            XCTAssertEqual(error as? LinkedInitialStateDecoder.Refusal, .malformed, line: line)
        }
    }

    // MARK: - Pinned to the schema

    func testTheConsumersKeySetsAreTheSchemasAtEveryLevel() throws {
        let schema = try Self.schema()
        let definitions = try XCTUnwrap(schema["$defs"] as? [String: Any])
        func shape(of object: [String: Any]) throws -> LinkedInitialStateDecoder.Shape {
            let properties = try XCTUnwrap(object["properties"] as? [String: Any])
            let required = try Set(XCTUnwrap(object["required"] as? [String]))
            let optional = Set(properties.keys).subtracting(required)
            return LinkedInitialStateDecoder.Shape(required: required, optional: optional)
        }
        XCTAssertEqual(LinkedInitialStateDecoder.shapes["root"], try shape(of: schema))
        for name in ["contact", "permissions", "member", "group", "conversation", "settings"] {
            XCTAssertEqual(
                LinkedInitialStateDecoder.shapes[name],
                try shape(of: XCTUnwrap(definitions[name] as? [String: Any])),
                "\(name) drifted from the schema"
            )
            XCTAssertEqual(
                try XCTUnwrap(definitions[name] as? [String: Any])["additionalProperties"] as? Bool, false,
                "\(name) is no longer closed in the schema"
            )
        }
    }

    // MARK: - The published vector

    func testTheVectorDecodesToTheStatePublishedForIt() throws {
        let data = try LinkedInitialStateDecoder.decode(Self.vectorSnapshot())

        XCTAssertEqual(data.contacts.map(\.aci), [
            "11111111-1111-4111-8111-111111111111",
            "22222222-2222-4222-8222-222222222222",
            "33333333-3333-4333-8333-333333333333",
        ])
        XCTAssertEqual(data.contacts[0].numberHashes.count, 2)
        XCTAssertEqual(data.contacts[0].profileKey, Data(repeating: 0xA1, count: 32))
        XCTAssertEqual(data.contacts[2].username, "cara.07")
        XCTAssertEqual(data.groups.count, 1)
        XCTAssertEqual(data.groups[0].key, Data(repeating: 0x6B, count: 32))
        XCTAssertEqual(data.groups[0].revision, 3)
        XCTAssertEqual(data.groups[0].members.map(\.role), [.admin, .member], "roster order is kept")
        XCTAssertEqual(data.conversations.map(\.id), ["conv-alice", "conv-cara", "conv-group", "note-to-self"])
        XCTAssertNil(data.conversations[1].title, "an absent title stays absent")
        XCTAssertEqual(data.settings.defaultTimerSeconds, 604_800)
        XCTAssertEqual(data.settings.findByNumber, .nobody)
        XCTAssertEqual(data.settings.username, "phone.42")
    }

    func testThePublishedChunkIsDecodedByteForByteThroughTheContentDocument() throws {
        let chunk = try XCTUnwrap(Self.fixture()["chunks"] as? [String]).first
        let document = try ContentDocument.decode(Data(XCTUnwrap(chunk).utf8))
        guard case let .snapshotChunk(parsed) = document else { return XCTFail("not a snapshotChunk") }
        XCTAssertEqual(parsed.total, 1)
        XCTAssertEqual(parsed.data, try Self.vectorSnapshot())
        XCTAssertNoThrow(try LinkedInitialStateDecoder.decode(parsed.data))
    }

    // MARK: - Refusals

    func testAnUnknownKeyAtAnyLevelRefusesTheDocument() throws {
        try assertRefused(mutated { $0["extra"] = 1 }, "root")
        try assertRefused(mutated {
            var contacts = $0["contacts"] as? [[String: Any]] ?? []
            contacts[0]["name"] = "Alice"
            $0["contacts"] = contacts
        }, "contact")
        try assertRefused(mutated {
            var groups = $0["groups"] as? [[String: Any]] ?? []
            var permissions = groups[0]["permissions"] as? [String: Any] ?? [:]
            permissions["kickMembers"] = "admins"
            groups[0]["permissions"] = permissions
            $0["groups"] = groups
        }, "group permissions")
        try assertRefused(mutated {
            var settings = $0["settings"] as? [String: Any] ?? [:]
            settings["appLock"] = true
            $0["settings"] = settings
        }, "settings")
    }

    func testAMissingRequiredKeyOrANullRefusesTheDocument() throws {
        try assertRefused(mutated { $0.removeValue(forKey: "settings") }, "missing settings")
        try assertRefused(mutated {
            var settings = $0["settings"] as? [String: Any] ?? [:]
            settings["username"] = NSNull()
            $0["settings"] = settings
        }, "a null optional")
        try assertRefused(mutated {
            var conversations = $0["conversations"] as? [[String: Any]] ?? []
            conversations[0].removeValue(forKey: "requestState")
            $0["conversations"] = conversations
        }, "missing requestState")
    }

    func testWrongTypesEnumsVersionsAndIdentifiersRefuseTheDocument() throws {
        try assertRefused(mutated { $0["v"] = 2 }, "v 2")
        try assertRefused(mutated {
            var settings = $0["settings"] as? [String: Any] ?? [:]
            settings["readReceipts"] = 1
            $0["settings"] = settings
        }, "a number for a boolean")
        try assertRefused(mutated {
            var settings = $0["settings"] as? [String: Any] ?? [:]
            settings["findByNumber"] = "contacts"
            $0["settings"] = settings
        }, "an out-of-enum findByNumber")
        try assertRefused(mutated {
            var conversations = $0["conversations"] as? [[String: Any]] ?? []
            conversations[0]["kind"] = "channel"
            $0["conversations"] = conversations
        }, "an unknown kind")
        try assertRefused(mutated {
            var contacts = $0["contacts"] as? [[String: Any]] ?? []
            contacts[0]["aci"] = "11111111-1111-4111-8111-11111111111G"
            $0["contacts"] = contacts
        }, "a malformed aci")
        try assertRefused(mutated {
            var contacts = $0["contacts"] as? [[String: Any]] ?? []
            contacts[0]["aci"] = "AAAAAAAA-1111-4111-8111-111111111111"
            $0["contacts"] = contacts
        }, "an uppercase aci")
    }

    func testKeysOfTheWrongLengthAndNegativeTimersRefuseTheDocument() throws {
        try assertRefused(mutated {
            var contacts = $0["contacts"] as? [[String: Any]] ?? []
            contacts[0]["profileKey"] = Data(count: 31).base64EncodedString()
            $0["contacts"] = contacts
        }, "a 31-byte profile key")
        try assertRefused(mutated {
            var groups = $0["groups"] as? [[String: Any]] ?? []
            groups[0]["key"] = Data(count: 33).base64EncodedString()
            $0["groups"] = groups
        }, "a 33-byte group key")
        try assertRefused(mutated {
            var conversations = $0["conversations"] as? [[String: Any]] ?? []
            conversations[0]["timerSeconds"] = -1
            $0["conversations"] = conversations
        }, "a negative conversation timer")
        try assertRefused(mutated {
            var settings = $0["settings"] as? [String: Any] ?? [:]
            settings["defaultTimerSeconds"] = -5
            $0["settings"] = settings
        }, "a negative default timer")
    }

    func testAConversationInconsistentWithItsKindOrItsGroupRefusesTheDocument() throws {
        try assertRefused(mutated {
            var conversations = $0["conversations"] as? [[String: Any]] ?? []
            conversations[0].removeValue(forKey: "recipientAci")
            $0["conversations"] = conversations
        }, "a direct conversation without a recipient")
        try assertRefused(mutated {
            var conversations = $0["conversations"] as? [[String: Any]] ?? []
            conversations[0]["groupId"] = "44444444-4444-4444-8444-444444444444"
            $0["conversations"] = conversations
        }, "a direct conversation naming a group")
        try assertRefused(mutated {
            var conversations = $0["conversations"] as? [[String: Any]] ?? []
            conversations[2]["groupId"] = "55555555-5555-4555-8555-555555555555"
            $0["conversations"] = conversations
        }, "a group conversation whose group is not carried")
    }

    func testDuplicateMergeKeysRefuseTheDocument() throws {
        try assertRefused(mutated {
            let contacts = $0["contacts"] as? [[String: Any]] ?? []
            $0["contacts"] = contacts + [contacts[0]]
        }, "a repeated contact aci")
        try assertRefused(mutated {
            let conversations = $0["conversations"] as? [[String: Any]] ?? []
            $0["conversations"] = conversations + [conversations[0]]
        }, "a repeated conversation id")
        try assertRefused(mutated {
            let groups = $0["groups"] as? [[String: Any]] ?? []
            $0["groups"] = groups + [groups[0]]
        }, "a repeated group id")
    }

    func testBytesThatAreNotAJSONObjectAreRefused() {
        assertRefused(Data("[]".utf8), "an array")
        assertRefused(Data("not json".utf8), "text")
        assertRefused(Data(), "nothing")
    }

    // MARK: - One parse, same refusals (MSGR-11.255-IOS)

    /// The snapshot can be 32 MiB, so it is parsed once, by the typed decoder. The parse count is not observable
    /// through the API, so this sweeps the decoder's source for the untyped parse that used to run first.
    func testTheDocumentIsParsedOnceByTheTypedDecoder() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/MsgrProtocol/LinkedInitialStateDecoder.swift")
        let source = try String(contentsOf: url, encoding: .utf8)
        XCTAssertFalse(
            source.contains("JSONSerialization"),
            "the decoder parses the document a second time; walk the keys inside the typed decode"
        )
        XCTAssertTrue(source.contains("JSONDecoder()"), "the decoder no longer reads the bytes with JSONDecoder")
    }

    func testAnUnknownKeyInAGroupAMemberOrAConversationRefusesTheDocument() throws {
        try assertRefused(mutated {
            var groups = $0["groups"] as? [[String: Any]] ?? []
            groups[0]["color"] = "blue"
            $0["groups"] = groups
        }, "group")
        try assertRefused(mutated {
            var groups = $0["groups"] as? [[String: Any]] ?? []
            var members = groups[0]["members"] as? [[String: Any]] ?? []
            members[0]["name"] = "Alice"
            groups[0]["members"] = members
            $0["groups"] = groups
        }, "group member")
        try assertRefused(mutated {
            var conversations = $0["conversations"] as? [[String: Any]] ?? []
            conversations[0]["lastMessage"] = "hi"
            $0["conversations"] = conversations
        }, "conversation")
    }

    func testANullOptionalAtAnyLevelRefusesTheDocument() throws {
        try assertRefused(mutated {
            var contacts = $0["contacts"] as? [[String: Any]] ?? []
            contacts[0]["profileKey"] = NSNull()
            $0["contacts"] = contacts
        }, "contact profileKey")
        try assertRefused(mutated {
            var groups = $0["groups"] as? [[String: Any]] ?? []
            groups[0]["name"] = NSNull()
            $0["groups"] = groups
        }, "group name")
        try assertRefused(mutated {
            var conversations = $0["conversations"] as? [[String: Any]] ?? []
            conversations[0]["title"] = NSNull()
            $0["conversations"] = conversations
        }, "conversation title")
        try assertRefused(mutated {
            var settings = $0["settings"] as? [String: Any] ?? [:]
            settings["username"] = NSNull()
            $0["settings"] = settings
        }, "settings username")
    }
}
